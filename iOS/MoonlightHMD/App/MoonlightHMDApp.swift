import SwiftUI
import UIKit

@main
struct MoonlightHMDApp: App {
    @StateObject private var trackerManager = ARHandTrackerManager()
    @StateObject private var controllerManager = GameControllerManager.shared
    @StateObject private var pairingManager = MoonlightPairingManager.shared
    private let streamer = BinaryUDPStreamer()

    @AppStorage("pc_target_ip") private var pcTargetIP: String = "192.168.0.13"

    init() {
        // iPhone画面のスリープ（消灯）を絶対発生させない！
        UIApplication.shared.isIdleTimerDisabled = true
    }

    var body: some Scene {
        WindowGroup {
            ContentView(
                trackerManager: trackerManager,
                controllerManager: controllerManager,
                pairingManager: pairingManager,
                streamer: streamer,
                targetIP: $pcTargetIP
            )
        }
    }
}

struct ContentView: View {
    @ObservedObject var trackerManager: ARHandTrackerManager
    @ObservedObject var controllerManager: GameControllerManager
    @ObservedObject var pairingManager: MoonlightPairingManager
    let streamer: BinaryUDPStreamer
    @Binding var targetIP: String

    @ObservedObject var vrSettings = VRSettingsManager.shared

    @State private var isStreaming = false

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.07, blue: 0.10).edgesIgnoringSafeArea(.all)

            if isStreaming {
                // VR HMD 純粋フルスクリーンVRレンダリング画面
                ZStack(alignment: .bottomTrailing) {
                    VRRenderViewRepresentable(hostIP: targetIP)
                        .edgesIgnoringSafeArea(.all)

                    Button(action: toggleStreaming) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 24))
                            .foregroundColor(Color.white.opacity(0.4))
                            .padding(20)
                    }
                }
            } else {
                ScrollView {
                    VStack(spacing: 18) {
                        VStack(spacing: 4) {
                            Text("Moonlight 6DoF VR HMD")
                                .font(.title2)
                                .foregroundColor(.white)
                                .bold()
                            Text("Sunshine / GameStream VR Controller & 6DoF")
                                .font(.caption2)
                                .foregroundColor(.gray)
                        }

                        // 接続設定カード
                        VStack(alignment: .leading, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("SteamVR PC IP Address:")
                                    .font(.caption)
                                    .foregroundColor(.gray)
                                TextField("192.168.x.x", text: $targetIP)
                                    .textFieldStyle(RoundedBorderTextFieldStyle())
                                    .keyboardType(.decimalPad)
                            }

                            Divider().background(Color.gray.opacity(0.3))

                            Toggle(isOn: $vrSettings.isHandTrackingEnabled) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("21-joint Hand Tracking")
                                        .foregroundColor(.white)
                                        .font(.subheadline)
                                    Text("Vision landmarks from the rear camera; depth is estimated")
                                        .foregroundColor(.gray)
                                        .font(.caption2)
                                }
                            }



                            Divider().background(Color.gray.opacity(0.3))

                            Button(action: toggleStreaming) {
                                HStack {
                                    Image(systemName: "play.fill")
                                    Text("Start VR HMD Mode")
                                        .bold()
                                }
                                .font(.headline)
                                .padding()
                                .frame(maxWidth: .infinity)
                                .background(LinearGradient(gradient: Gradient(colors: [Color.blue, Color.purple]), startPoint: .leading, endPoint: .trailing))
                                .foregroundColor(.white)
                                .cornerRadius(12)
                            }
                        }
                        .padding()
                        .background(Color.white.opacity(0.08))
                        .cornerRadius(14)
                        .padding(.horizontal)

                        // 🎮 Joy-Con / Gamepad 接続ステータスカード
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Image(systemName: "gamecontroller.fill")
                                    .foregroundColor(controllerManager.isConnected ? .green : .gray)
                                Text("VR Controller (Joy-Con / Gamepad):")
                                    .font(.caption)
                                    .bold()
                                    .foregroundColor(.white)
                            }
                            Text(controllerManager.controllerStatusDescription)
                                .font(.caption2)
                                .foregroundColor(controllerManager.isConnected ? .green : .orange)
                            
                            Text("💡 Joy-Conの [+] または [-] ボタンは SteamVR Home (ダッシュボード) ボタンとして動作します")
                                .font(.caption2)
                                .foregroundColor(.cyan)
                                .bold()
                                .padding(.top, 2)
                        }
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.white.opacity(0.06))
                        .cornerRadius(10)
                        .padding(.horizontal)

                        // 📊 トラッキング状態カード
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Tracking Status:")
                                .foregroundColor(.yellow)
                                .font(.caption)
                                .bold()
                            Text("• Head: \(String(format: "%.2f, %.2f, %.2f", trackerManager.headPosition.x, trackerManager.headPosition.y, trackerManager.headPosition.z))")
                                .foregroundColor(.white)
                                .font(.caption2)
                            Text("• Camera: \(trackerManager.trackingStatus)")
                                .foregroundColor(.white)
                                .font(.caption2)
                            Text("• Left Hand: \(trackerManager.leftHandData?.isTracked == 1 ? "Tracked" : "Not detected")")
                                .foregroundColor(.white)
                                .font(.caption2)
                            Text("• Right Hand: \(trackerManager.rightHandData?.isTracked == 1 ? "Tracked" : "Not detected")")
                                .foregroundColor(.white)
                                .font(.caption2)
                            Text("• Controller: \(controllerManager.controllerStatusDescription)")
                                .foregroundColor(controllerManager.isConnected ? .green : .orange)
                                .font(.caption2)
                            Text("Finger skeleton is transmitted independently; buttons/sticks come only from the physical controller.")
                                .foregroundColor(.gray)
                                .font(.caption2)
                        }
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.white.opacity(0.04))
                        .cornerRadius(10)
                        .padding(.horizontal)
                    }
                    .padding(.vertical)
                }
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true

            trackerManager.onTrackingDataUpdated = { headPos, headRot, left, right in
                // Hand landmarks are telemetry only. All controller buttons,
                // triggers and sticks are sourced from GameController.framework.
                if isStreaming {
                    streamer.sendPacket(headPos: headPos, headRot: headRot, leftHand: left, rightHand: right)
                }
            }

            if vrSettings.isHandTrackingEnabled {
                trackerManager.startTracking()
            }
        }
        .onChange(of: vrSettings.isHandTrackingEnabled) { enabled in
            if enabled {
                trackerManager.startTracking()
            } else {
                trackerManager.stopTracking()
            }
        }
    }

    private func toggleStreaming() {
        if isStreaming {
            streamer.stop()
            isStreaming = false
        } else {
            UIApplication.shared.isIdleTimerDisabled = true
            streamer.connect(targetIP: targetIP, port: 9050)
            if vrSettings.isHandTrackingEnabled {
                trackerManager.startTracking()
            }
            isStreaming = true
        }
    }
}

// SwiftUI 向け VR Metal ビューブリッジ
struct VRRenderViewRepresentable: UIViewControllerRepresentable {
    var hostIP: String

    func makeUIViewController(context: Context) -> MoonlightVRViewController {
        let vc = MoonlightVRViewController()
        vc.hostIP = hostIP
        return vc
    }

    func updateUIViewController(_ uiViewController: MoonlightVRViewController, context: Context) {
        uiViewController.hostIP = hostIP
    }
}

