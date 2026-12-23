@file:Suppress("PropertyName")

package eu.kanade.tachiyomi.source.model

class SChapterImpl : SChapter {

    override var url: String = ""

    override var name: String = ""

    override var date_upload: Long = 0

    override var chapter_number: Float = -1f

    private var _scanlators: List<String>? = null

    override var scanlator: String? = null
        set(value) {
            field = value
            _scanlators = null
        }

    private var _memo: kotlinx.serialization.json.JsonObject? = kotlinx.serialization.json.JsonObject(emptyMap())

    override var memo: kotlinx.serialization.json.JsonObject?
        get() = _memo ?: kotlinx.serialization.json.JsonObject(emptyMap())
        set(value) {
            _memo = value ?: kotlinx.serialization.json.JsonObject(emptyMap())
        }

    override var thumbnail: SChapter.Thumbnail? = null
    override var hasMusic: Boolean = false

    override fun getScanlators(): List<String> {
        return _scanlators
            ?: scanlator?.split(",")?.map { it.trim() }?.filterNot { it.isBlank() }?.distinct()
            ?: emptyList()
    }

    override fun setScanlators(scanlators: List<String>?) {
        val cleaned = scanlators?.map { it.trim() }?.filterNot { it.isBlank() }?.distinct() ?: emptyList()
        scanlator = cleaned.takeIf { it.isNotEmpty() }?.joinToString(", ")
        _scanlators = cleaned
    }
}
