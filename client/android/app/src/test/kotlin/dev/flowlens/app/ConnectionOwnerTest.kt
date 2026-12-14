package dev.flowlens.app

// Standalone JVM regression checks. Compile with ConnectionOwner.kt and run the
// resulting jar with java -jar (kotlinc ... -include-runtime -d owner-test.jar).
fun main() {
    val uid = 10369
    val app = "example.phone"
    val fallback = "UID $uid"
    for (id in listOf(-1, 0, 1000)) {
        val actual = connectionOwnerName(id, false, { throw AssertionError("unexpected lookup") }, { false })
        check(actual == if (id < 0) "" else "UID $id")
    }
    check(connectionOwnerName(uid, true, { arrayOf(app) }, { it == app }) == app)
    check(connectionOwnerName(uid, true, { arrayOf(app) }, { false }) == fallback)
    for (packages in listOf(null, emptyArray(), arrayOf(" "), arrayOf(app, "example.other"))) {
        check(connectionOwnerName(uid, true, { packages }, { true }) == fallback)
    }
    check(connectionOwnerName(uid, true, { throw SecurityException() }, { true }) == fallback)
    check(connectionOwnerName(uid, true, { arrayOf(app) }, { throw Exception() }) == fallback)
}
