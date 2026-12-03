"""Independent protocol v1 peers; Python standard library, IPv4 loopback only."""
import base64
import datetime
import hashlib
import json
import os
import socket
import ssl
import struct
import sys
import uuid

def uid():
    return str(uuid.uuid4())

class Peer:
    def __init__(self, invite, role, saved=None, denied=False):
        assert invite["caSHA256"] == hashlib.sha256(base64.b64decode(invite["caDER"])).hexdigest()
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        ctx.minimum_version = ssl.TLSVersion.TLSv1_3
        ctx.load_verify_locations(cadata=ssl.DER_cert_to_PEM_cert(base64.b64decode(invite["caDER"])))
        self.sock = ctx.wrap_socket(socket.create_connection(("127.0.0.1", invite["port"]), timeout=5),
                                    server_hostname=invite["dnsName"])
        key = base64.b64encode(os.urandom(16)).decode()
        self.sock.sendall(("GET /v1 HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n"
                           "Sec-WebSocket-Version: 13\r\nSec-WebSocket-Protocol: tallycam.v1\r\nSec-WebSocket-Key: "
                           + key + "\r\n\r\n").encode())
        headers = b""
        while not headers.endswith(b"\r\n\r\n"):
            headers += self.read(1)
        assert b"101" in headers.splitlines()[0] and b"tallycam.v1" in headers
        self.id = saved["id"] if saved else uid()
        self.secret = saved["secret"] if saved else os.urandom(32).hex()
        self.session = self.epoch = None
        if not saved:
            self.request("pair.claim", dict(inviteId=invite["inviteId"], inviteSecret=invite["inviteSecret"],
                          deviceName=role, credential=self.secret), "pair.accepted")
        if denied:
            assert self.request("auth.open",dict(credential=self.secret,requestedMode=role),"error")["code"] == "unauthenticated"
            self.sock.close()
            return
        auth = self.request("auth.open", dict(credential=self.secret, requestedMode=role), "auth.ok")
        self.session, self.epoch = auth["sessionId"], auth["epochId"]

    def read(self, n):
        buf = b""
        while len(buf) < n:
            chunk = self.sock.recv(n - len(buf))
            if not chunk:
                raise EOFError("peer disconnected")
            buf += chunk
        return buf

    def send(self, kind, payload):
        env = dict(v=1, type=kind, id=uid(), senderId=self.id, sessionId=self.session,
                   epochId=self.epoch, ts=datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="milliseconds").replace("+00:00","Z"), payload=payload)
        data = json.dumps(env).encode()
        mask = os.urandom(4)
        header = bytes((129, 128 | len(data))) if len(data) < 126 else bytes((129,254)) + struct.pack("!H",len(data))
        self.sock.sendall(header + mask + bytes(b ^ mask[i%4] for i,b in enumerate(data)))
        return env["id"]

    def receive(self):
        h, length = self.read(2)
        assert h == 129 and length < 128
        if length == 126:
            length = struct.unpack("!H",self.read(2))[0]
        if length == 127:
            length = struct.unpack("!Q",self.read(8))[0]
        frame = json.loads(self.read(length))
        if frame["type"] == "heartbeat.ping":
            self.send("heartbeat.pong",frame["payload"])
        return frame

    def until(self, kind):
        while True:
            f = self.receive()
            if f["type"] == kind:
                return f["payload"]
            if f["type"] == "error":
                raise RuntimeError(f["payload"])

    def request(self, kind, payload, expect="command.result"):
        correlation = self.send(kind,payload)
        result = self.until(expect)
        assert result["requestId"] == correlation
        return result

    def snapshot(self):
        self.send("sync.request",{})
        self.until("snapshot.begin")
        records = []
        while True:
            f = self.receive()
            if f["type"] == "snapshot.end":
                return records
            assert f["type"] == "snapshot.page"
            records.extend(f["payload"]["records"])

def main():
    config = json.load(open(sys.argv[1]))
    if len(sys.argv) == 3:
        resume = json.load(open(sys.argv[2]))
        Peer(config["invites"][0],"operator",resume["revoked"],denied=True)
        peer = Peer(config["invites"][0],"operator",resume)
        assert peer.session == resume["session"] and peer.epoch != resume["epoch"]
        peer.snapshot()
        assert peer.until("talk.offer")["messageId"] == resume["pending"]
        peer.request("talk.receipt",dict(messageId=resume["pending"],state="acknowledged"))
        peer.sock.close()
        return
    director, first, second = [Peer(i,i["role"]) for i in config["invites"]]
    camera = config["camera"]
    fields = dict(kind="camera",resourceId=camera,operation="update",expectedVersion=1,
                  fields=dict(name="Camera one",source=dict(switcherId=config["switcher"],inputId="1")))
    assert first.request("resource.write",fields,"error")["code"] == "forbidden"
    assert director.request("resource.write",fields)["resourceVersion"] == 2
    assert director.request("resource.write",fields,"error")["code"] == "conflict"
    for peer in [first,second]:
        director.request("resource.write",dict(kind="assignment",operation="create",resourceId=peer.id,
                         expectedVersion=0,fields=dict(cameraId=camera)))
        rows = peer.snapshot()
        assert any(r["kind"]=="cameraState" and r["id"]==camera and r["state"] in ["program","preview","standby"] for r in rows)
        assert [r["id"] for r in rows if r["kind"]=="device"] == [peer.id]
    mid = uid()
    assert director.request("talk.send",dict(messageId=mid,target=dict(kind="cameras",cameraIds=[camera]),text="Stand by"))["recipientCount"] == 2
    for peer in [first,second]:
        assert peer.until("talk.offer")["messageId"] == mid
        peer.request("talk.receipt",dict(messageId=mid,state="acknowledged"))
    assert sum(r.get("state")=="acknowledged" for r in director.snapshot()) == 2
    first.sock.close()
    pending = uid()
    assert director.request("talk.send",dict(messageId=pending,target=dict(kind="devices",deviceIds=[first.id]),text="After restart"))["recipientCount"] == 1
    with open(os.path.join(os.path.dirname(sys.argv[1]),"resume.json"),"w") as output:
        json.dump(dict(id=first.id,secret=first.secret,epoch=first.epoch,session=first.session,pending=pending,
                       revoked=dict(id=second.id,secret=second.secret)),output)
    for peer in [director,second]:
        peer.sock.close()

if __name__ == "__main__":
    main()
