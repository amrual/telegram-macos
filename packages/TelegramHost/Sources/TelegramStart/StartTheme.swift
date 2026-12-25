import Foundation
import InAppSettings
import LocalAnimations
import LoomCore
import LoomUI
import TelegramTheme

enum StartTheme {
    static let menuIcons = MenuIconFrames { image in LoomColorSpace(name: LoomColorSpace.sRGB).map { (Data(image.pixels), $0) } }

    static func install(liteMode: @escaping () -> LiteMode) {
        TelegramThemeHooks.install(TelegramThemeHooks(image: { TelegramVectorIcons.named($0.rawValue) ?? LoomImage(size: CGSize(width: 1, height: 1)) }, icons: generateIcons(from:bubbled:),
                                                      setDefaultTheme: setDefaultTheme(for:), liteMode: liteMode, darkAppearance: { theme }))
        setDefaultTheme()
    }
}
