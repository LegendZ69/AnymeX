package android.os

class Bundle {
    private val map = HashMap<String, Any?>()

    fun putString(key: String?, value: String?) {
        if (key != null) map[key] = value
    }

    fun getString(key: String?): String? = key?.let { map[it] as? String }

    fun getString(key: String?, defaultValue: String?): String? = getString(key) ?: defaultValue

    fun containsKey(key: String?): Boolean = key != null && map.containsKey(key)
}
