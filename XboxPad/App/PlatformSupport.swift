import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import Photos
import UIKit
#elseif os(macOS)
import AppKit
import IOKit.pwr_mgt
#endif

/// Centralized cross-platform bridge so XboxPad runs natively on iPadOS, iPhone (iOS), and macOS
/// (Apple Silicon & Intel) while sharing 100% of its RustCore, Metal, MetalFX, and SwiftUI layers.
enum XboxPlatform {
    static var isPhone: Bool {
        #if os(iOS)
        return UIDevice.current.userInterfaceIdiom == .phone
        #else
        return false
        #endif
    }

    static var isMac: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    static var deviceDisplayName: String {
        #if os(macOS)
        return "Mac"
        #else
        return isPhone ? "iPhone" : "iPad"
        #endif
    }

    @MainActor
    static var localDeviceName: String {
        #if os(iOS)
        return UIDevice.current.name
        #elseif os(macOS)
        return Host.current().localizedName ?? "Mac"
        #endif
    }

    static func copyToClipboard(_ string: String) {
        #if os(iOS)
        UIPasteboard.general.string = string
        #elseif os(macOS)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(string, forType: .string)
        #endif
    }

    static func readClipboard() -> String? {
        #if os(iOS)
        return UIPasteboard.general.string
        #elseif os(macOS)
        return NSPasteboard.general.string(forType: .string)
        #endif
    }

    static func clearClipboard() {
        #if os(iOS)
        UIPasteboard.general.string = ""
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        #endif
    }

    @MainActor
    static var potentialEDRHeadroom: CGFloat {
        #if os(iOS)
        return UIScreen.main.potentialEDRHeadroom
        #elseif os(macOS)
        return NSScreen.main?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1.0
        #endif
    }

    @MainActor
    static func openSystemControllerSettings() {
        #if os(iOS)
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
        #elseif os(macOS)
        if let url = URL(string: "x-apple.systempreferences:com.apple.Game-Controller-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
        #endif
    }

    #if os(macOS)
    @MainActor private static var sleepAssertionID: IOPMAssertionID = 0
    @MainActor private static var hasSleepAssertion: Bool = false
    #endif

    @MainActor
    static func setIdleSleepDisabled(_ disabled: Bool) {
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = disabled
        #elseif os(macOS)
        if disabled {
            guard !hasSleepAssertion else { return }
            let reason = "XboxPad active game stream" as CFString
            let rc = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason,
                &sleepAssertionID
            )
            if rc == kIOReturnSuccess {
                hasSleepAssertion = true
            }
        } else if hasSleepAssertion {
            IOPMAssertionRelease(sleepAssertionID)
            sleepAssertionID = 0
            hasSleepAssertion = false
        }
        #endif
    }

    /// On iPhone, automatically rotate into landscape when a game stream begins, and restore
    /// portrait/all orientations cleanly when exiting the stream.
    @MainActor
    static func setPreferredLandscapeForStreaming(_ landscape: Bool) {
        #if os(iOS)
        guard isPhone else { return }
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) ?? UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first else {
            return
        }
        let mask: UIInterfaceOrientationMask = landscape ? .landscape : .allButUpsideDown
        let prefs = UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: mask)
        scene.requestGeometryUpdate(prefs) { _ in }
        #endif
    }

    #if os(macOS)
    @MainActor private static var savedWindowTitleVisibility: NSWindow.TitleVisibility?
    @MainActor private static var savedTitlebarTransparent: Bool?
    @MainActor private static var savedToolbarVisible: Bool?
    @MainActor private static var savedHadFullSizeContentView: Bool?
    @MainActor private static weak var chromeModifiedWindow: NSWindow?

    @MainActor
    static var isKeyWindowFullScreen: Bool {
        let win = chromeModifiedWindow ?? NSApp.keyWindow ?? NSApp.mainWindow
        return win?.styleMask.contains(.fullScreen) ?? false
    }

    @MainActor
    static func toggleWindowFullScreen() {
        (chromeModifiedWindow ?? NSApp.keyWindow ?? NSApp.mainWindow)?.toggleFullScreen(nil)
    }

    /// Hide macOS window toolbar / titlebar / floating TabView capsule while actively streaming
    /// so the game fills the window cleanly without top chrome, restoring everything on exit.
    @MainActor
    static func setStreamingWindowChromeHidden(_ hidden: Bool) {
        let targetWindow = hidden
            ? (NSApp.keyWindow ?? NSApp.mainWindow)
            : (chromeModifiedWindow ?? NSApp.keyWindow ?? NSApp.mainWindow)
        guard let window = targetWindow else { return }

        if hidden {
            if chromeModifiedWindow !== window {
                savedWindowTitleVisibility = window.titleVisibility
                savedTitlebarTransparent = window.titlebarAppearsTransparent
                savedToolbarVisible = window.toolbar?.isVisible
                savedHadFullSizeContentView = window.styleMask.contains(.fullSizeContentView)
                chromeModifiedWindow = window
            }
            window.toolbar?.isVisible = false
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            if !window.styleMask.contains(.fullSizeContentView) {
                window.styleMask.insert(.fullSizeContentView)
            }
            // Re-apply on the next runloop turn after SwiftUI finishes tearing down TabView's NSToolbar
            DispatchQueue.main.async { [weak window] in
                guard let window, chromeModifiedWindow === window else { return }
                window.toolbar?.isVisible = false
                window.titleVisibility = .hidden
                window.titlebarAppearsTransparent = true
            }
        } else {
            if let hadFull = savedHadFullSizeContentView, !hadFull {
                window.styleMask.remove(.fullSizeContentView)
            }
            if let vis = savedWindowTitleVisibility {
                window.titleVisibility = vis
            }
            if let trans = savedTitlebarTransparent {
                window.titlebarAppearsTransparent = trans
            }
            if let tbVis = savedToolbarVisible {
                window.toolbar?.isVisible = tbVis
            }
            savedWindowTitleVisibility = nil
            savedTitlebarTransparent = nil
            savedToolbarVisible = nil
            savedHadFullSizeContentView = nil
            chromeModifiedWindow = nil
        }
    }

    @MainActor
    static func applyWindowAspectLock(_ locked: Bool) {
        guard let window = chromeModifiedWindow ?? NSApp.keyWindow ?? NSApp.mainWindow else { return }
        if locked {
            window.contentAspectRatio = NSSize(width: 16, height: 9)
            let isFullScreen = window.styleMask.contains(.fullScreen)
            if !isFullScreen {
                let currentContent = window.contentLayoutRect.size
                let targetHeight = round(currentContent.width * 9.0 / 16.0)
                if abs(currentContent.height - targetHeight) > 8, targetHeight >= 360 {
                    window.setContentSize(NSSize(width: currentContent.width, height: targetHeight))
                }
            }
        } else {
            window.contentAspectRatio = NSSize(width: 0, height: 0)
        }
    }
    #endif

    /// Save a lossless PNG screenshot from the decoded CGImage:
    /// - iOS / iPadOS: writes directly to Photos library.
    /// - macOS: writes PNG directly to `~/Pictures/XboxPad/XboxPad-YYYYMMDD-HHmmss.png`.
    static func savePNGScreenshot(
        _ cgImage: CGImage,
        completion: @escaping @Sendable (Bool, String) -> Void
    ) {
        let w = cgImage.width
        let h = cgImage.height

        #if os(iOS)
        let image = UIImage(cgImage: cgImage)
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                completion(false, "请在系统设置中允许 XboxPad 写入相册")
                return
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            } completionHandler: { success, error in
                if success {
                    completion(true, "原画截屏已存入相册 (\(w)×\(h))")
                } else {
                    completion(false, "截屏保存失败：\(error?.localizedDescription ?? "未知错误")")
                }
            }
        }
        #elseif os(macOS)
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            let baseDir = fm.urls(for: .picturesDirectory, in: .userDomainMask).first
                ?? fm.urls(for: .desktopDirectory, in: .userDomainMask).first
                ?? fm.homeDirectoryForCurrentUser
            let outDir = baseDir.appendingPathComponent("XboxPad", isDirectory: true)
            do {
                try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
            } catch {
                completion(false, "无法创建截屏目录：\(error.localizedDescription)")
                return
            }
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let filename = "XboxPad-\(formatter.string(from: Date())).png"
            let outURL = outDir.appendingPathComponent(filename)
            guard let dest = CGImageDestinationCreateWithURL(
                outURL as CFURL,
                UTType.png.identifier as CFString,
                1,
                nil
            ) else {
                completion(false, "无法创建 PNG 截屏文件")
                return
            }
            CGImageDestinationAddImage(dest, cgImage, nil)
            if CGImageDestinationFinalize(dest) {
                completion(true, "原画截屏已存至 图片/XboxPad (\(w)×\(h))")
            } else {
                completion(false, "PNG 截屏写入失败")
            }
        }
        #endif
    }

    static let alipayDonateQRURL = "https://qr.alipay.com/fkx16378zrz7k1rxaimfxbc"

    /// Save a bundled asset image (such as the Alipay sponsorship QR code) to Photos on iOS/iPadOS
    /// or `~/Pictures/XboxPad/` on macOS so users can scan from album when needed.
    static func saveBundledImage(
        named assetName: String,
        filename: String,
        successLabel: String,
        completion: @escaping @Sendable (Bool, String) -> Void
    ) {
        #if os(iOS)
        guard let image = UIImage(named: assetName) else {
            completion(false, "未找到内置图片资源")
            return
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                completion(false, "请在系统设置中允许 XboxPad 写入相册")
                return
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            } completionHandler: { success, error in
                if success {
                    completion(true, "\(successLabel)已存入相册，可在支付宝「扫一扫 → 相册」识别")
                } else {
                    completion(false, "保存失败：\(error?.localizedDescription ?? "未知错误")")
                }
            }
        }
        #elseif os(macOS)
        guard let nsImage = NSImage(named: assetName),
              let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            completion(false, "未找到内置图片资源")
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            let baseDir = fm.urls(for: .picturesDirectory, in: .userDomainMask).first
                ?? fm.urls(for: .desktopDirectory, in: .userDomainMask).first
                ?? fm.homeDirectoryForCurrentUser
            let outDir = baseDir.appendingPathComponent("XboxPad", isDirectory: true)
            do {
                try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
            } catch {
                completion(false, "无法创建保存目录：\(error.localizedDescription)")
                return
            }
            let outURL = outDir.appendingPathComponent(filename)
            guard let dest = CGImageDestinationCreateWithURL(
                outURL as CFURL,
                UTType.png.identifier as CFString,
                1,
                nil
            ) else {
                completion(false, "无法创建 PNG 文件")
                return
            }
            CGImageDestinationAddImage(dest, cgImage, nil)
            if CGImageDestinationFinalize(dest) {
                completion(true, "\(successLabel)已存至 图片/XboxPad/\(filename)")
            } else {
                completion(false, "PNG 写入失败")
            }
        }
        #endif
    }

    #if os(iOS)
    @MainActor
    static func openAlipayDonate() {
        let encoded = alipayDonateQRURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? alipayDonateQRURL
        if let appURL = URL(string: "alipays://platformapi/startapp?saId=10000007&qrcode=\(encoded)") {
            UIApplication.shared.open(appURL) { opened in
                if !opened, let webURL = URL(string: alipayDonateQRURL) {
                    UIApplication.shared.open(webURL)
                }
            }
        } else if let webURL = URL(string: alipayDonateQRURL) {
            UIApplication.shared.open(webURL)
        }
    }
    #endif
}

extension View {
    @ViewBuilder
    func xboxNoAutocapitalization() -> some View {
        #if os(iOS)
        self.textInputAutocapitalization(.never)
        #else
        self
        #endif
    }

    @ViewBuilder
    func xboxInlineNavigationTitle() -> some View {
        #if os(iOS)
        self.navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    @ViewBuilder
    func xboxHideSystemChrome() -> some View {
        #if os(iOS)
        self
            .statusBarHidden(true)
            .persistentSystemOverlays(.hidden)
        #else
        self
        #endif
    }

    @ViewBuilder
    func xboxStreamPresentation<Item: Identifiable, StreamContent: View>(
        item: Binding<Item?>,
        @ViewBuilder content: @escaping (Item) -> StreamContent
    ) -> some View {
        #if os(iOS)
        self.fullScreenCover(item: item, content: content)
        #elseif os(macOS)
        Group {
            if let active = item.wrappedValue {
                content(active)
                    .transition(.opacity)
                    .toolbar(.hidden, for: .windowToolbar)
            } else {
                self
            }
        }
        #endif
    }
}

extension Notification.Name {
    static let xboxpadToggleFullscreen = Notification.Name("com.elliot.xboxpad.cmd.toggleFullscreen")
    static let xboxpadToggleOverlay = Notification.Name("com.elliot.xboxpad.cmd.toggleOverlay")
    static let xboxpadOpenSettings = Notification.Name("com.elliot.xboxpad.cmd.openSettings")
    static let xboxpadCaptureScreenshot = Notification.Name("com.elliot.xboxpad.cmd.captureScreenshot")
    static let xboxpadToggleRecording = Notification.Name("com.elliot.xboxpad.cmd.toggleRecording")
    static let xboxpadSaveReplay = Notification.Name("com.elliot.xboxpad.cmd.saveReplay")
    static let xboxpadToggleMic = Notification.Name("com.elliot.xboxpad.cmd.toggleMic")
    static let xboxpadCheckUpdates = Notification.Name("com.elliot.xboxpad.cmd.checkUpdates")
    static let xboxpadQuickLaunchConsole = Notification.Name("com.elliot.xboxpad.cmd.quickLaunchConsole")
    static let xboxpadToggleKeymapHUD = Notification.Name("com.elliot.xboxpad.cmd.toggleKeymapHUD")
    static let xboxpadPointerLockChanged = Notification.Name("com.elliot.xboxpad.cmd.pointerLockChanged")
}
