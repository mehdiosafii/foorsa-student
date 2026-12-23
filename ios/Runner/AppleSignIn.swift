import AuthenticationServices
import Flutter
import UIKit

/// Apple's own sign-in sheet, for the public app, Foorsa: Study in China (social_sign_in.dart).
/// The students' own app never asks for it and is built without the entitlement.
///
/// The page's challenge is the request's nonce: Apple writes it into what it signs, so the answer
/// serves that request alone. What goes back is Apple's one-time code, which only Foorsa's server
/// can trade, and the first name the person agreed to share, which Apple gives once.
final class AppleSignIn: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
  private var answer: FlutterResult?
  private var controller: ASAuthorizationController?

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "ma.foorsa.student/apple-sign-in", binaryMessenger: registrar.messenger())
    let sheet = AppleSignIn()
    channel.setMethodCallHandler { call, result in
      guard call.method == "signIn", let nonce = call.arguments as? String else {
        result(FlutterMethodNotImplemented)
        return
      }
      sheet.open(nonce: nonce, result: result)
    }
  }

  private func open(nonce: String, result: @escaping FlutterResult) {
    guard answer == nil else {
      result(FlutterError(code: "busy", message: "The sheet is open", details: nil))
      return
    }
    let request = ASAuthorizationAppleIDProvider().createRequest()
    request.requestedScopes = [.fullName, .email]
    request.nonce = nonce
    let sheet = ASAuthorizationController(authorizationRequests: [request])
    sheet.delegate = self
    sheet.presentationContextProvider = self
    answer = result
    controller = sheet
    sheet.performRequests()
  }

  private func finish(_ value: Any?) {
    let result = answer
    answer = nil
    controller = nil
    result?(value)
  }

  func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
    let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }
    return windows.first { $0.isKeyWindow } ?? windows.first ?? ASPresentationAnchor()
  }

  func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
    guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
      let data = credential.authorizationCode, let code = String(data: data, encoding: .utf8)
    else {
      finish(FlutterError(code: "failed", message: "Apple gave no code", details: nil))
      return
    }
    finish(["code": code, "firstName": credential.fullName?.givenName ?? ""])
  }

  func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
    if (error as? ASAuthorizationError)?.code == .canceled {
      finish(["cancelled": true])
      return
    }
    // Apple's words and code only: nothing about the person is in them.
    let refusal = error as NSError
    finish(FlutterError(code: "failed", message: "\(refusal.domain) \(refusal.code)", details: nil))
  }
}
