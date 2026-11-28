# iPhoneVR - Moonlight 改造 6DoF 指トラッキング ＆ Switchコントローラー VR HMD システム

iPhone単体を**SteamVR対応の6DoF頭部トラッキング ＋ 両手指21関節指トラッキング ＋ Nintendo Switch Joy-Con/ProコンVRコントローラー対応 VR HMD**化するフルセット実装プロジェクトです。

---

## 🚀 主な機能・特徴

1. **🥽 VR HMD 映像表示（実験段階）**:
   - 現在のHMDアプリはPCキャプチャ映像をHTTP MJPEGで受信する暫定経路です。
   - MetalによるSBS表示・歪み補正シェーダーはありますが、Moonlight CoreのセッションとVR Metal描画はまだ統合されていません。
   - `processDecodedFrame(pixelBuffer:)` はBGRAとNV12（Video Range / Full Range）を受け取り、CVMetalTextureCache経由でMetalへ渡せます。NV12は2プレーンのY/CbCrを専用YUVシェーダーで変換します。
   - 既存Moonlightの `VideoDecoderRenderer` にも、H.264/HEVCのVideoToolboxデコード済みCVPixelBufferを受け取る任意コールバックを追加しました。既存の `AVSampleBufferDisplayLayer` 表示は維持し、追加デコードに失敗しても従来表示を妨げない構成です。
   - HMDターゲットには `MoonlightMetalFrameSink` を追加し、デコード済みフレームを `MoonlightVRViewController.processDecodedFrame` へ渡すためのMain-thread adapterを用意しました。ただし、Moonlight Core自体はまだMoonlightHMDターゲットへ統合されておらず、StreamManagerのコールバックからこのsinkを生成・接続する処理は未完了です。現在のMJPEG経路は引き続き暫定です。
   - 現段階では既存の表示用デコードとMetal用デコードを並行実行するため、検証用コールバックを有効にするとデコード負荷・消費電力が増えます。最終統合では二重デコードを避ける専用レンダラーへ切り替える必要があります。
2. **🖐️ Vision 21ランドマーク検出（実験段階）**:
   - Apple Vision Frameworkで21点の手ランドマークを検出してSteamVR側へ送信します。
   - 現在の深度は推定値を含み、Quest相当の関節ごとの正確な3D姿勢を保証するものではありません。
   - 実機での追跡精度・遅延・安定性の検証が必要です。
3. **🎮 Nintendo Switch コントローラー ＆ Gamepad 連携（カメラトラッキング融合）**:
   - `GameController.framework` により、iPhoneにBluetooth接続した Nintendo Switch Joy-Con (L/R) や Switch Pro Controller、Xbox/PSコントローラーを自動認識。
   - 物理コントローラーのボタン（ABXY, Trigger/ZL/ZR, Grip/L/R, スティック, スティック押し込み, メニュー）をSteamVR Inputに連動。
   - コントローラー/手の位置はiPhoneカメラで正確に6DoFトラッキングしつつ、物理ボタン・スティック操作が可能！

---

## ⚡ 自動ビルド ＆ CI/CD (GitHub Actions)

本リポジトリには **GitHub Actions ワークフロー** ([`.github/workflows/ios_build.yml`](file:///c:/Users/USER/OneDrive/Desktop/iphoneVR/.github/workflows/ios_build.yml)) が組み込まれています。

- **iOSアプリ (`MoonlightHMD.app`)**:
  - GitHub ActionsでMoonlightHMDをビルドします。加えて、既存Moonlight iOSターゲットもビルドし、デコーダー変更を別途検証します。
- **PC側 SteamVR ドライバ (`driver_iphonevr.dll`)**:
  - `windows-latest` ランナーが MSVC/CMake で自動コンパイルし、ビルド済みドライバを出力します。

---

## 🛠️ ワンクリック セットアップ手順

### PC側 (SteamVR ドライバのセットアップ)
1. 本リポジトリ内の [`setup_steamvr_driver.bat`](file:///c:/Users/USER/OneDrive/Desktop/iphoneVR/setup_steamvr_driver.bat) をダブルクリックで実行。
2. 自動で SteamVR に `driver_iphonevr` が追加・登録されます。
3. （独自ビルドする場合）[`build_pc_driver.bat`](file:///c:/Users/USER/OneDrive/Desktop/iphoneVR/build_pc_driver.bat) をダブルクリックすると C++ ドライバ DLL が自動ビルドされます。

### iPhone側 (iOSアプリのインストール ＆ コントローラー接続)
1. （Switch Joy-Con / Proコンを使用する場合）iPhoneの「設定」➔「Bluetooth」から Joy-Con (L)/(R) または Proコントローラーをペアリング。
2. アプリを起動し、PCのIPアドレスを指定して **「Start VR HMD Mode」** をタップ！

---

## 🎯 クリティカル最適化ポイントの実装一覧

- **① 21関節➔31ボーン Skeletal & Gamepad 入力**: [`hand_controller_driver.cpp`](file:///c:/Users/USER/OneDrive/Desktop/iphoneVR/SteamVR_Driver/src/hand_controller_driver.cpp)
- **② GameController.framework (Joy-Con/Gamepad)**: [`GameControllerManager.swift`](file:///c:/Users/USER/OneDrive/Desktop/iphoneVR/iOS/MoonlightHMD/Input/GameControllerManager.swift)
- **③ 21関節 & 指Curl計算 ＆ スムージング**: [`ARHandTrackerManager.swift`](file:///c:/Users/USER/OneDrive/Desktop/iphoneVR/iOS/MoonlightHMD/ARTracking/ARHandTrackerManager.swift)
- **④ DirectModeオフ (仮想HMD)**: [`default.vrsettings`](file:///c:/Users/USER/OneDrive/Desktop/iphoneVR/SteamVR_Driver/driver_iphonevr/resources/settings/default.vrsettings)
- **⑤ Metalゼロコピー表示 (`CVMetalTextureCache`)**: [`MoonlightVRViewController.swift`](file:///c:/Users/USER/OneDrive/Desktop/iphoneVR/iOS/MoonlightHMD/VRRender/MoonlightVRViewController.swift)
- **⑥ C struct バイナリ UDP送信**: [`BinaryUDPStreamer.swift`](file:///c:/Users/USER/OneDrive/Desktop/iphoneVR/iOS/MoonlightHMD/Network/BinaryUDPStreamer.swift)
