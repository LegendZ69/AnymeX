@file:Suppress("PropertyName")

package eu.kanade.tachiyomi.source.model

class SMangaImpl : SManga {

    override var url: String = ""

    override var title: String = ""

    override var artist: String? = null

    override var author: String? = null

    override var description: String? = null

    private var _genres: List<String>? = null

    override var genre: String? = null
        set(value) {
            field = value
            _genres = null
        }

    override fun getGenres(): List<String> {
        return _genres
            ?: genre?.split(",")?.map { it.trim() }?.filterNot { it.isBlank() }?.distinct()
            ?: emptyList()
    }

    override fun setGenres(genres: List<String>?) {
        val cleaned = genres?.map { it.trim() }?.filterNot { it.isBlank() }?.distinct() ?: emptyList()
        genre = cleaned.takeIf { it.isNotEmpty() }?.joinToString(", ")
        _genres = cleaned
    }

    override var status: Int = 0

    override var thumbnail_url: String? = null

    override var update_strategy: UpdateStrategy = UpdateStrategy.ALWAYS_UPDATE

    override var initialized: Boolean = false

    private var _memo: kotlinx.serialization.json.JsonObject? = kotlinx.serialization.json.JsonObject(emptyMap())

    override var memo: kotlinx.serialization.json.JsonObject?
        get() = _memo ?: kotlinx.serialization.json.JsonObject(emptyMap())
        set(value) {
            _memo = value ?: kotlinx.serialization.json.JsonObject(emptyMap())
        }

    override var banner: String? = null

    override var contentRating: SManga.ContentRating? = null

    override var readingMode: SManga.ReadingMode? = null

    override var trackers: Map<SManga.Tracker, String> = emptyMap()
}
