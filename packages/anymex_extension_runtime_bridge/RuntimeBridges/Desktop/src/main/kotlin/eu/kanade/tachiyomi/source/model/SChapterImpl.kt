@file:Suppress("PropertyName")

package eu.kanade.tachiyomi.source.model

class SChapterImpl : SChapter {

    override var url: String = ""

    override var name: String = ""

    override var date_upload: Long = 0

    override var chapter_number: Float = -1f

    override var scanlator: String? = null
    override var memo: kotlinx.serialization.json.JsonObject? = kotlinx.serialization.json.JsonObject(emptyMap())
    override var thumbnail: SChapter.Thumbnail? = null
    override var hasMusic: Boolean = false
    private var _scanlators: List<String>? = null
    override var scanlators: List<String>?
        get() = _scanlators ?: scanlator?.split(", ")?.map { it.trim() }?.filterNot { it.isBlank() }
        set(value) {
            _scanlators = value
            scanlator = value?.joinToString(", ")
        }
}
