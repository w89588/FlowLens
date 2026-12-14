package dev.flowlens.app

// This value is also the exact app filter key. Never pick the first shared package
// or attach a label to the package name.
internal inline fun connectionOwnerName(
    uid: Int,
    isApplication: Boolean,
    packages: () -> Array<out String>?,
    verify: (String) -> Boolean
): String {
    if (uid < 0) return ""
    val fallback = "UID $uid"
    if (!isApplication) return fallback
    return try {
        val name = packages()?.singleOrNull()
        if (!name.isNullOrBlank() && verify(name)) name else fallback
    } catch (_: Exception) {
        // The package may be invisible, removed or blocked by the ROM.
        fallback
    }
}
