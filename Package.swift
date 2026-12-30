// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Koma",
    defaultLocalization: "ja",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "KomaApp", targets: ["KomaApp"]),
        .executable(name: "koma-cli", targets: ["koma-cli"]),
    ],
    targets: [
        // モデル・編集操作・テンプレート・音の生成と解析（UI と描画に依存しない）
        .target(name: "KomaCore"),
        // AVFoundation / Core Image による描画・再生・書き出し
        .target(name: "KomaRender", dependencies: ["KomaCore"],
                swiftSettings: [.unsafeFlags(["-Xcc", "-DACCELERATE_NEW_LAPACK"])]),
        // iPad のコントローラとの通信。iPad アプリ（iPad/）も同じソースを使う
        .target(name: "KomaLink"),
        // SwiftUI + AppKit のアプリ本体
        .executableTarget(name: "KomaApp", dependencies: ["KomaCore", "KomaRender", "KomaLink"]),
        // 画面なしでテンプレート適用・書き出しをするコマンド
        .executableTarget(name: "koma-cli", dependencies: ["KomaCore", "KomaRender"]),
        .testTarget(name: "KomaCoreTests", dependencies: ["KomaCore"]),
        .testTarget(name: "KomaLinkTests", dependencies: ["KomaLink"]),
        .testTarget(name: "KomaRenderTests", dependencies: ["KomaCore", "KomaRender"]),
    ],
    swiftLanguageModes: [.v5]
)
