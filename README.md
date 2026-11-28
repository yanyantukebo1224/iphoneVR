# iPhoneVR - Moonlight 改造 6DoF 指トラッキング ＆ Switchコントローラー VR HMD システム

iPhone単体を**SteamVR対応の6DoF頭部トラッキング ＋ 両手指21関節指トラッキング ＋ Nintendo Switch Joy-Con/ProコンVRコントローラー対応 VR HMD**化するフルセット実装プロジェクトです。

---

## 🚀 主な機能・特徴

1. **🥽 VR HMD 映像表示（実験段階）**:
   - 現在のHMDアプリはPC画面キャプチャをHTTP MJPEGで受信する暫定経路です。これは現状モノスコピックなデスクトップミラーであり、SteamVRの左右別レンダーターゲットを取得する経路はまだ実装されていません。
   - 以前のシェーダーは16:9映像を左右の目へ複製していました。この挙動を削除し、SBS（左目・右目が別画像）入力でない場合は「MONOSCOPIC SOURCE」と表示してVR映像として誤表示しないようにしました。
   - PC側キャプチャは固定16:9への引き伸ばしをやめ、対象ウィンドウのアスペクト比を維持して送信します。SteamVRミラーがSBSを出力する場合に、左右画像の比率を壊さずiPhone側へ渡すための修正です。
   - SBS入力時は左右の半分を別々の目へ割り当て、レンズ歪み補正を適用します。ただし、現状のPCキャプチャはウィンドウ画像を取得する方式です。SteamVR compositorから左右別のミラーテクスチャを直接取得する経路はまだ未実装で、一般的なモノラルミラーでは立体視になりません。
   - `processDecodedFrame(pixelBuffer:)` はBGRAとNV12（Video Range / Full Range）を受け取り、CVMetalTextureCache経由でMetalへ渡せます。NV12は2プレーンのY/CbCrを専用YUVシェーダーで変換します。
   - 既存Moonlightの `VideoDecoderRenderer` にも、H.264/HEVCのVideoToolboxデコード済みCVPixelBufferを受け取る任意コールバックを追加しました。既存の `AVSampleBufferDisplayLayer` 表示は維持し、追加デコードに失敗しても従来表示を妨げない構成です。
   - HMDターゲットには `MoonlightMetalFrameSink` を追加し、デコード済みフレームを `MoonlightVRViewController.processDecodedFrame` へ渡すためのMain-thread adapterを用意しました。ただし、Moonlight Core自体はまだMoonlightHMDターゲットへ統合されておらず、StreamManagerのコールバックからこのsinkを生成・接続する処理は未完了です。現在のMJPEG経路は引き続き暫定です。
   - 現段階では既存の表示用デコードとMetal用デコードを並行実行するため、検証用コールバックを有効にするとデコード負荷・消費電力が増えます。最終統合では二重デコードを避ける専用レンダラーへ切り替える必要があります。
2. **🖐️ Vision 21ランドマーク検出（実験段階）**:
   - Apple Vision Frameworkで左右それぞれ最大21点の手ランドマークを検出し、Visionのchirality情報で左右を分類します（画面上の左右位置による誤判定を回避）。
   - 各関節のconfidenceを確認し、低信頼点は除外。手の見かけの大きさからカメラ相対深度を推定し、手ごとに関節座標を平滑化します。
   - 親指・人差し指・中指・薬指・小指のカール値を関節角度から算出し、SteamVR側の31ボーン変換へ渡します。
   - MCP（指の付け根）の相対位置から指の開き（splay）も推定し、PC側のSteamVRスケルトン生成へ反映します。
   - 指の骨格・関節位置・カール・開きはトラッキングデータとして送信します。ボタン・Trigger・Grip・スティックはGameController.frameworkで接続した物理コントローラーからのみ取得し、手のジェスチャーで代用しません。
   - PC側の手首姿勢クォータニオン変換は、回転行列のtraceが正の場合だけでなく全分岐を処理するよう修正しました。特定方向を向いた際に姿勢が恒等回転へ戻る問題を避けます。
   - Vision入力の画像向きをiPhoneのLandscapeLeft/Rightに合わせるよう修正しました。従来はARFrameのカメラ画像を常に.upとして処理していたため、ランドスケープ時に手の検出方向が90/180度ずれる可能性がありました。
   - カメラ権限・ARKit開始失敗・割り込み・検出中/未検出をアプリの状態表示へ出すようにしました。
   - iPhone16eのようにLiDARを搭載しない機種では深度は推定値です。Quest相当の正確な3D関節追跡を保証するものではなく、実機での座標・遅延・安定性の検証が必要です。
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
