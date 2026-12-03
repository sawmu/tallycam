#include "TCATEM.h"
#import <Foundation/Foundation.h>
#include <TargetConditionals.h>

#if TARGET_OS_OSX && __has_include("BMDSwitcherAPIDispatch.cpp")
#include "BMDSwitcherAPIDispatch.cpp"
#define TC_HAS_ATEM 1
#elif TARGET_OS_OSX && __has_include("/Applications/Blackmagic ATEM Switchers/Developer SDK/Mac OS X/include/BMDSwitcherAPIDispatch.cpp")
#include "/Applications/Blackmagic ATEM Switchers/Developer SDK/Mac OS X/include/BMDSwitcherAPIDispatch.cpp"
#define TC_HAS_ATEM 1
#endif

#if TC_HAS_ATEM
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <memory>
#include <mutex>

template<class T> struct ReleaseCOM {
    void operator()(T *p) const { if (p) p->Release(); }
};
template<class T> using Ref = std::unique_ptr<T, ReleaseCOM<T>>;

// Never call an SDK method while holding the notification mutex. SDK callbacks
// run on a vendor thread and only signal the reader.
class Monitor final : public IBMDSwitcherCallback {
    std::atomic<ULONG> refs{1};
    std::mutex mutex;
    std::condition_variable change;
    unsigned long long ticks = 0;
    bool disconnected = false;
public:
    HRESULT QueryInterface(REFIID iid, LPVOID *out) override {
        if (!out) return E_POINTER;
        const auto unknown = CFUUIDGetUUIDBytes(IUnknownUUID);
        if (memcmp(&iid, &IID_IBMDSwitcherCallback, sizeof(iid)) && memcmp(&iid, &unknown, sizeof(iid))) {
            *out = nullptr;
            return E_NOINTERFACE;
        }
        *out = static_cast<IBMDSwitcherCallback *>(this);
        AddRef();
        return S_OK;
    }
    ULONG AddRef() override { return ++refs; }
    ULONG Release() override {
        const ULONG remaining = --refs;
        if (!remaining) delete this;
        return remaining;
    }
    HRESULT Notify(BMDSwitcherEventType event, BMDSwitcherVideoMode) override {
        std::lock_guard<std::mutex> guard(mutex);
        if (event == bmdSwitcherEventTypeDisconnected) disconnected = true;
        else if (event == bmdSwitcherEventTypeTimeCodeChanged) ++ticks;
        else return S_OK;
        change.notify_all();
        return S_OK;
    }
    bool online() { std::lock_guard<std::mutex> guard(mutex); return !disconnected; }
    TCATEMStatus confirm(IBMDSwitcher *device) {
        std::unique_lock<std::mutex> lock(mutex);
        if (disconnected) return TCATEMTransport;
        const auto before = ticks;
        lock.unlock();
        if (device->RequestTimeCode() != S_OK) return TCATEMTransport;
        lock.lock();
        if (!change.wait_for(lock, std::chrono::milliseconds(800), [&] { return disconnected || ticks != before; }))
            return TCATEMTimeout;
        return disconnected ? TCATEMTransport : TCATEMOK;
    }
};

struct TCATEMSession {
    Ref<IBMDSwitcher> device;
    Ref<Monitor> monitor{new Monitor};
    bool registered = false;
    ~TCATEMSession() { if (registered) device->RemoveCallback(monitor.get()); }
};

bool TCATEMRuntimeAvailable() {
    Ref<IBMDSwitcherDiscovery> factory(CreateBMDSwitcherDiscoveryInstance());
    return bool(factory);
}

TCATEMSession *TCATEMOpen(CFStringRef address, TCATEMStatus *status) {
    Ref<IBMDSwitcherDiscovery> factory(CreateBMDSwitcherDiscoveryInstance());
    if (!factory) { *status = TCATEMUnavailable; return nullptr; }
    IBMDSwitcher *raw = nullptr;
    BMDSwitcherConnectToFailure why = bmdSwitcherConnectToFailureNoResponse;
    auto session = std::make_unique<TCATEMSession>();
    auto hr = factory->ConnectTo(address, &raw, &why);
    session->device.reset(raw);
    if (hr != S_OK || !raw) {
        *status = why == bmdSwitcherConnectToFailureIncompatibleFirmware ? TCATEMIncompatible : TCATEMTransport;
        return nullptr;
    }
    if (raw->AddCallback(session->monitor.get()) != S_OK) { *status = TCATEMTransport; return nullptr; }
    session->registered = true;
    *status = TCATEMOK;
    return session.release();
}

static NSArray *readExternalInputs(IBMDSwitcher *device) {
    IBMDSwitcherInputIterator *rawIterator = nullptr;
    auto hr = device->CreateIterator(IID_IBMDSwitcherInputIterator, reinterpret_cast<void **>(&rawIterator));
    Ref<IBMDSwitcherInputIterator> iterator(rawIterator);
    if (hr != S_OK || !iterator) return nil;
    NSMutableArray *rows = [NSMutableArray array];
    while (true) {
        IBMDSwitcherInput *rawInput = nullptr;
        hr = iterator->Next(&rawInput);
        Ref<IBMDSwitcherInput> input(rawInput);
        if (hr == S_FALSE) return rows;
        if (hr != S_OK || !input) return nil;
        BMDSwitcherPortType type;
        if (input->GetPortType(&type) != S_OK) return nil;
        if (type != bmdSwitcherPortTypeExternal) continue;
        BMDSwitcherInputId inputId;
        bool program, preview;
        CFStringRef name = nullptr;
        if (input->GetInputId(&inputId) != S_OK || input->GetLongName(&name) != S_OK || !name) return nil;
        id programFlag = input->IsProgramTallied(&program) == S_OK ? @(program) : [NSNull null];
        id previewFlag = input->IsPreviewTallied(&preview) == S_OK ? @(preview) : [NSNull null];
        [rows addObject:@{@"id": [@(inputId) stringValue], @"name": (__bridge NSString *)name,
                          @"program": programFlag, @"preview": previewFlag}];
        CFRelease(name);
    }
}

CFDataRef TCATEMCopySnapshot(TCATEMSession *session, TCATEMStatus *status) {
    @autoreleasepool {
        *status = session->monitor->confirm(session->device.get());
        if (*status != TCATEMOK) return nullptr;
        *status = TCATEMInventory;
        CFStringRef model = nullptr;
        if (session->device->GetProductName(&model) != S_OK || !model) return nullptr;
        NSDictionary *identity = @{@"model": (__bridge NSString *)model};
        CFRelease(model);
        NSArray *first = readExternalInputs(session->device.get());
        // Avoid publishing a visible cut halfway through enumeration.
        NSArray *second = first ? readExternalInputs(session->device.get()) : nil;
        if (!second) return nullptr;
        bool stable = [first isEqualToArray:second];
        NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"model":identity[@"model"], @"inputs":second, @"stable":@(stable)}
                                                       options:0 error:nullptr];
        if (!session->monitor->online()) { *status = TCATEMTransport; return nullptr; }
        if (!data) return nullptr;
        *status = TCATEMOK;
        return CFDataCreateCopy(nullptr, (__bridge CFDataRef)data);
    }
}

void TCATEMClose(TCATEMSession *session) { delete session; }
#else
bool TCATEMRuntimeAvailable() { return false; }
TCATEMSession *TCATEMOpen(CFStringRef, TCATEMStatus *status) { *status = TCATEMUnavailable; return nullptr; }
CFDataRef TCATEMCopySnapshot(TCATEMSession *, TCATEMStatus *status) { *status = TCATEMUnavailable; return nullptr; }
void TCATEMClose(TCATEMSession *) {}
#endif
