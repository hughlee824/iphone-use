import Foundation

extension NativeHIDAdapter {
    /// Holding Control keeps the system selector open. All motion is relative
    /// to a fresh highlight, never a guessed row number or an app button.
    func selectKeyboard(read: () -> KeyboardMenu?, choose: (Set<KeyboardSource>) -> KeyboardSource,
                        selectorAfter: TimeInterval = 0, checkHealth: () throws -> Void) throws -> KeyboardSource {
        try checkHealth()
        // A second Control-Space during the previous selector's dismissal
        // can advance the old selector instead of opening a fresh one.
        if selectorAfter > uptime() { try pauseKeyboard(selectorAfter - uptime(), checkHealth: checkHealth) }
        let control: UInt8 = 0xe0
        // The picker can disappear while Control is still down. After an
        // idle second, an arrow can move the editor caret. Each delivered
        // stroke starts a new window, independent of the number of rows.
        var pickerActiveUntil = TimeInterval.infinity
        func stroke(_ key: UInt8) throws -> Bool {
            try checkHealth()
            let now = uptime()
            if now >= pickerActiveUntil { return false }
            pickerActiveUntil = now + 1
            try sendKeys([control, key])
            try pauseKeyboard(0.070, checkHealth: checkHealth)
            try sendKeys([control])
            try pauseKeyboard(0.075, checkHealth: checkHealth)
            return true
        }
        keysDown = true
        do {
            try sendKeys([control])
            try pauseKeyboard(0.090, checkHealth: checkHealth)
            _ = try stroke(0x2c)
            var selected = KeyboardSource.unknown
            if let menu = read() ?? read() {
                // A late inventory can still inform the plan. Release the
                // modifier and let the layout session use its live source
                // if the transient highlight has expired.
                let destination = choose(Set(menu.sources))
                if let distance = menu.distance(to: destination), distance != 0 {
                    var remaining = abs(distance)
                    while remaining > 0, try stroke(distance > 0 ? 0x51 : 0x52) { remaining -= 1 }
                    if remaining == 0 { selected = destination }
                } else if uptime() < pickerActiveUntil {
                    selected = menu.sources[menu.highlighted]
                }
            }
            try sendKeys([])
            keysDown = false
            return selected
        } catch {
            inputUncertain = true
            throw ActionFailure(code: "native_input_uncertain",
                                description: "Keyboard source change interrupted. Inspect the current input method.",
                                possiblyExecuted: true, requiresObservation: true,
                                result: ["sourceChangeAttempted": true, "cleanup": release()])
        }
    }
}
