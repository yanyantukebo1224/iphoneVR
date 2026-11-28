import Foundation
import GameController
import Combine

class GameControllerManager: ObservableObject {
    static let shared = GameControllerManager()

    @Published var isConnected: Bool = false
    @Published var connectedControllersCount: Int = 0
    @Published var controllerStatusDescription: String = "No Controller Connected"

    private var leftController: GCController?
    private var rightController: GCController?
    private var primaryController: GCController?

    init() {
        setupObservers()
        refreshControllers()
    }

    private func setupObservers() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(controllerDidConnect),
            name: .GCControllerDidConnect,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(controllerDidDisconnect),
            name: .GCControllerDidDisconnect,
            object: nil
        )
    }

    @objc private func controllerDidConnect(_ notification: Notification) {
        refreshControllers()
    }

    @objc private func controllerDidDisconnect(_ notification: Notification) {
        refreshControllers()
    }

    func refreshControllers() {
        let controllers = GCController.controllers()
        DispatchQueue.main.async {
            self.connectedControllersCount = controllers.count
            self.isConnected = !controllers.isEmpty

            if controllers.isEmpty {
                self.controllerStatusDescription = "No physical controller connected"
                self.leftController = nil
                self.rightController = nil
                self.primaryController = nil
                return
            }

            self.leftController = nil
            self.rightController = nil
            self.primaryController = controllers.first

            var names: [String] = []

            for controller in controllers {
                let vendor = controller.vendorName ?? "Gamepad"
                names.append(vendor)

                // Nintendo Switch Joy-Con (L) / (R) の自動判別
                if vendor.lowercased().contains("joy-con (l)") || vendor.lowercased().contains("left") {
                    self.leftController = controller
                } else if vendor.lowercased().contains("joy-con (r)") || vendor.lowercased().contains("right") {
                    self.rightController = controller
                }
            }

            // 単一コントローラー (Pro-Con, Xbox, PS, MFi) の場合
            if self.leftController == nil && self.rightController == nil, let mainCtrl = self.primaryController {
                self.rightController = mainCtrl // 右手をメイン操作に
            }

            self.controllerStatusDescription = "Connected: " + names.joined(separator: ", ")
        }
    }

    func getInputData(for chirality: UInt32) -> ControllerInputData {
        var inputData = ControllerInputData()
        let controllers = GCController.controllers()
        guard !controllers.isEmpty else {
            inputData.isConnected = 0
            return inputData
        }

        var selectedController: GCController? = nil
        for ctrl in controllers {
            let name = (ctrl.vendorName ?? "").lowercased()
            if chirality == 0 && (name.contains("joy-con (l)") || name.contains("left") || name.contains("(l)")) {
                selectedController = ctrl
                break
            } else if chirality == 1 && (name.contains("joy-con (r)") || name.contains("right") || name.contains("(r)")) {
                selectedController = ctrl
                break
            }
        }

        // 単一の汎用ゲームパッド (Xbox/PS/ProCon) の場合
        if selectedController == nil {
            let firstName = (controllers.first?.vendorName ?? "").lowercased()
            let isStrictRight = firstName.contains("joy-con (r)") || firstName.contains("right") || firstName.contains("(r)")
            let isStrictLeft = firstName.contains("joy-con (l)") || firstName.contains("left") || firstName.contains("(l)")

            if isStrictRight {
                if chirality == 1 { selectedController = controllers.first }
            } else if isStrictLeft {
                if chirality == 0 { selectedController = controllers.first }
            } else {
                // A single full-size controller drives both virtual hands:
                // left hand receives its left stick/trigger, right hand its
                // right stick/trigger. With two pads, assign one per hand.
                if controllers.count > 1 {
                    selectedController = chirality == 0 ? controllers[0] : controllers[1]
                } else {
                    selectedController = controllers.first
                }
            }
        }

        guard let controller = selectedController else {
            return inputData
        }

        inputData.isConnected = 1
        var mask: UInt32 = 0

        // 1. ExtendedGamepad
        if let gamepad = controller.extendedGamepad {
            if gamepad.buttonA.isPressed { mask |= ControllerButtonBits.btnAorX }
            if gamepad.buttonB.isPressed { mask |= ControllerButtonBits.btnBorY }
            if gamepad.buttonX.isPressed { mask |= ControllerButtonBits.btnXorPlus }
            if gamepad.buttonY.isPressed { mask |= ControllerButtonBits.btnYorMinus }

            if chirality == 0 {
                // Left Joy-Con / Left Gamepad
                if gamepad.leftShoulder.isPressed { mask |= ControllerButtonBits.btnGripClick }
                if gamepad.leftTrigger.isPressed { mask |= ControllerButtonBits.btnTriggerClick }
                inputData.triggerValue = Float(gamepad.leftTrigger.value)
                inputData.gripValue = gamepad.leftShoulder.isPressed ? 1.0 : 0.0

                inputData.stickX = Float(gamepad.leftThumbstick.xAxis.value)
                inputData.stickY = Float(gamepad.leftThumbstick.yAxis.value)
                if let stickBtn = gamepad.leftThumbstickButton, stickBtn.isPressed {
                    mask |= ControllerButtonBits.btnThumbstickClick
                }
            } else {
                // Right Joy-Con / Right Gamepad
                if gamepad.rightShoulder.isPressed { mask |= ControllerButtonBits.btnGripClick }
                if gamepad.rightTrigger.isPressed { mask |= ControllerButtonBits.btnTriggerClick }
                inputData.triggerValue = Float(gamepad.rightTrigger.value)
                inputData.gripValue = gamepad.rightShoulder.isPressed ? 1.0 : 0.0

                inputData.stickX = Float(gamepad.rightThumbstick.xAxis.value)
                inputData.stickY = Float(gamepad.rightThumbstick.yAxis.value)
                if let stickBtn = gamepad.rightThumbstickButton, stickBtn.isPressed {
                    mask |= ControllerButtonBits.btnThumbstickClick
                }
            }

            // D-Pad
            if gamepad.dpad.up.isPressed { mask |= ControllerButtonBits.btnDpadUp }
            if gamepad.dpad.down.isPressed { mask |= ControllerButtonBits.btnDpadDown }
            if gamepad.dpad.left.isPressed { mask |= ControllerButtonBits.btnDpadLeft }
            if gamepad.dpad.right.isPressed { mask |= ControllerButtonBits.btnDpadRight }

            // Plus (+) / Minus (-) / Home / Menu / Options -> SteamVR System (Home) ボタン
            if gamepad.buttonMenu.isPressed { mask |= ControllerButtonBits.btnSystem }
            if let opt = gamepad.buttonOptions, opt.isPressed { mask |= ControllerButtonBits.btnSystem }
            if let home = gamepad.buttonHome, home.isPressed { mask |= ControllerButtonBits.btnSystem }
        }

        // 2. PhysicalInputProfile (iOS 14+ Switch Joy-Con / Pro-Con / 汎用ゲームパッド対応)
        if #available(iOS 14.0, *) {
            let profile = controller.physicalInputProfile
            for (elementName, element) in profile.elements {
                if let button = element as? GCControllerButtonInput, button.isPressed {
                    let key = elementName.lowercased()
                    
                    // Home / Plus / Minus / Options / Menu / Capture -> SteamVR System (Home) ボタン
                    if key.contains("plus") || key.contains("minus") || key.contains("home") || key.contains("capture") || key.contains("menu") || key.contains("options") || key.contains("share") || key.contains("start") || key.contains("select") {
                        mask |= ControllerButtonBits.btnSystem
                    }
                    else if key.contains("buttona") || key.contains("button south") { mask |= ControllerButtonBits.btnAorX }
                    else if key.contains("buttonb") || key.contains("button east") { mask |= ControllerButtonBits.btnBorY }
                    else if key.contains("buttonx") || key.contains("button west") { mask |= ControllerButtonBits.btnXorPlus }
                    else if key.contains("buttony") || key.contains("button north") { mask |= ControllerButtonBits.btnYorMinus }
                    else if key.contains("trigger") || key.contains("zl") || key.contains("zr") {
                        mask |= ControllerButtonBits.btnTriggerClick
                        inputData.triggerValue = max(inputData.triggerValue, Float(button.value))
                    }
                    else if key.contains("shoulder") || key.contains("button l") || key.contains("button r") || key.contains("sl") || key.contains("sr") {
                        mask |= ControllerButtonBits.btnGripClick
                        inputData.gripValue = 1.0
                    }
                    else if key.contains("thumbstick") || key.contains("stick button") {
                        mask |= ControllerButtonBits.btnThumbstickClick
                    }
                } else if let axis = element as? GCControllerAxisInput {
                    let key = elementName.lowercased()
                    // thumbstick / joystick のみ安全に抽出 (トリガーやジャイロの軸による誤上書きを完全防止)
                    if key.contains("thumbstick") || key.contains("joystick") || key.contains("stick") {
                        if key.contains("x") || key.contains("horizontal") {
                            if abs(axis.value) > 0.05 { inputData.stickX = Float(axis.value) }
                        } else if key.contains("y") || key.contains("vertical") {
                            if abs(axis.value) > 0.05 { inputData.stickY = Float(axis.value) }
                        }
                    }
                }
            }
        }

        // Joy-Con (L) の D-Pad (十字キー) をスティック移動入力としてもフォールバック連動
        if chirality == 0 {
            if (mask & ControllerButtonBits.btnDpadLeft) != 0 { inputData.stickX = -1.0 }
            if (mask & ControllerButtonBits.btnDpadRight) != 0 { inputData.stickX = 1.0 }
            if (mask & ControllerButtonBits.btnDpadUp) != 0 { inputData.stickY = 1.0 }
            if (mask & ControllerButtonBits.btnDpadDown) != 0 { inputData.stickY = -1.0 }
        }

        inputData.buttonMask = mask
        return inputData
    }
}