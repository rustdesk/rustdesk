package com.carriez.flutter_hbb

// Timer and Handler callbacks must carry the grant from enqueue time.
internal class InputGrant(private val permitted: (Long) -> Boolean) {
    @Volatile var current = 0L
        private set

    fun accept(token: Long, reset: () -> Unit): Boolean {
        if (token <= 0 || !permitted(token)) return false
        if (token != current) {
            reset()
            current = token
        }
        return true
    }

    // Zero is used only on the original, non-FamilyLink input path.
    fun valid(token: Long) = token == current && (token == 0L || permitted(token))
}
