#if canImport(CoreImage)
import CoreImage.CIFilterBuiltins
import Foundation

public enum InvitationQR {
  public static func image(_ invitation: String) -> CGImage? {
    let qr = CIFilter.qrCodeGenerator()
    qr.message = Data(invitation.utf8)
    qr.correctionLevel = "L"
    guard let code = qr.outputImage else { return nil }
    let bounds = code.extent.insetBy(dx: -4, dy: -4)
    let white = CIImage(color: .white).cropped(to: bounds)
    let printImage = code.composited(over: white).transformed(
      by: CGAffineTransform(scaleX: 6, y: 6))
    return CIContext().createCGImage(printImage, from: printImage.extent)
  }
}
#endif
