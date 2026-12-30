import CGPhoto2
import Foundation
import USBLink

struct GPhotoError: Error { let code: Int32 }

@discardableResult
func check(_ code: Int32) throws -> Int32 {
    guard code >= 0 else { throw GPhotoError(code: code) }
    return code
}

/// Reads and writes libgphoto2 configuration widgets. Works without a camera, so it can be tested.
enum Widgets {
    /// “actions” contains one-shot commands and “other” raw property codes, so both are left out.
    static let sections: Set<String> = ["settings", "status", "imgsettings", "capturesettings"]
    private static let maxRangeSteps = 200
    /// Numbers with too many values for a list. They are typed, and libgphoto2 refuses what the camera does not have.
    private static let typed: Set<String> = ["focusbracketingshots"]

    static func settings(in root: OpaquePointer) throws -> [HelperSetting] {
        try children(of: root).filter { sections.contains(try name(of: $0)) }.flatMap { try children(of: $0).compactMap(setting) }
    }

    static func contains(_ wanted: String, in root: OpaquePointer) -> Bool {
        var child: OpaquePointer?
        return gp_widget_get_child_by_name(root, wanted, &child) >= 0
    }

    static func setting(_ widget: OpaquePointer) throws -> HelperSetting? {
        var type = GP_WIDGET_WINDOW, readOnly: Int32 = 0, label: UnsafePointer<CChar>?
        try check(gp_widget_get_type(widget, &type))
        try check(gp_widget_get_readonly(widget, &readOnly))
        try check(gp_widget_get_label(widget, &label))
        let value: String
        var choices: [String] = []
        switch type {
        case GP_WIDGET_RADIO, GP_WIDGET_MENU, GP_WIDGET_TEXT:
            var text: UnsafeMutablePointer<CChar>?
            try check(gp_widget_get_value(widget, &text))
            value = text.map { String(cString: $0) } ?? ""
            if type != GP_WIDGET_TEXT {
                choices = try (0..<max(0, gp_widget_count_choices(widget))).map { index in
                    var choice: UnsafePointer<CChar>?
                    try check(gp_widget_get_choice(widget, index, &choice))
                    return choice.map { String(cString: $0) } ?? ""
                }
                if choices.isEmpty { readOnly = 1 }
            }
        case GP_WIDGET_TOGGLE:
            var state: Int32 = 0
            try check(gp_widget_get_value(widget, &state))
            // libgphoto2 uses 2 when it does not know the state.
            value = state == 0 ? "Off" : state == 1 ? "On" : "Unknown"
            choices = ["Off", "On"]
        case GP_WIDGET_RANGE:
            var number: Float = 0, low: Float = 0, high: Float = 0, step: Float = 0
            try check(gp_widget_get_value(widget, &number))
            try check(gp_widget_get_range(widget, &low, &high, &step))
            value = format(number)
            let steps = step > 0 ? Int(((high - low) / step).rounded()) : 0
            if (1...maxRangeSteps).contains(steps) { choices = (0...steps).map { format(low + Float($0) * step) } } else if try !typed.contains(name(of: widget)) { readOnly = 1 }
        default:
            return nil
        }
        return HelperSetting(name: try name(of: widget), label: label.map { String(cString: $0) } ?? "", value: value, choices: choices, isReadOnly: readOnly != 0)
    }

    static func write(_ value: String, to widget: OpaquePointer) throws {
        var type = GP_WIDGET_WINDOW
        try check(gp_widget_get_type(widget, &type))
        switch type {
        case GP_WIDGET_RADIO, GP_WIDGET_MENU, GP_WIDGET_TEXT:
            try check(value.withCString { gp_widget_set_value(widget, $0) })
        case GP_WIDGET_TOGGLE:
            var state: Int32 = value == "On" ? 1 : 0
            try check(gp_widget_set_value(widget, &state))
        case GP_WIDGET_RANGE:
            guard var number = Float(value) else { throw GPhotoError(code: GP_ERROR_BAD_PARAMETERS) }
            try check(gp_widget_set_value(widget, &number))
        default:
            throw GPhotoError(code: GP_ERROR_NOT_SUPPORTED)
        }
    }

    private static func children(of widget: OpaquePointer) throws -> [OpaquePointer] {
        try (0..<check(gp_widget_count_children(widget))).compactMap { index in
            var child: OpaquePointer?
            try check(gp_widget_get_child(widget, index, &child))
            return child
        }
    }

    private static func name(of widget: OpaquePointer) throws -> String {
        var name: UnsafePointer<CChar>?
        try check(gp_widget_get_name(widget, &name))
        return name.map { String(cString: $0) } ?? ""
    }

    private static func format(_ number: Float) -> String { String(format: "%g", number) }
}
