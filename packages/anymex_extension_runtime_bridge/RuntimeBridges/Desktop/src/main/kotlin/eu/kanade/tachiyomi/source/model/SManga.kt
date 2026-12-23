@file:Suppress("PropertyName")

package eu.kanade.tachiyomi.source.model

import java.io.Serializable

interface SManga : Serializable {

    var url: String

    var title: String

    var artist: String?

    var author: String?

    var description: String?

    var genre: String?

    var status: Int

    var thumbnail_url: String?

    var update_strategy: UpdateStrategy

    var initialized: Boolean

    var memo: kotlinx.serialization.json.JsonObject?

    var banner: String?
        get() = null
        set(_) {}

    var contentRating: ContentRating?
        get() = null
        set(_) {}

    var readingMode: ReadingMode?
        get() = null
        set(_) {}

    var trackers: Map<Tracker, String>
        get() = emptyMap()
        set(_) {}

    fun getGenres(): List<String> {
        if (genre.isNullOrBlank()) return emptyList()
        return genre?.split(",")?.map { it.trim() }?.filterNot { it.isBlank() }?.distinct() ?: emptyList()
    }

    fun setGenres(genres: List<String>?) {
        genre = genres?.map { it.trim() }?.filterNot { it.isBlank() }?.distinct()?.takeIf { it.isNotEmpty() }?.joinToString(", ")
    }

    fun copy() = create().also {
        it.url = url
        it.title = title
        it.artist = artist
        it.author = author
        it.description = description
        it.genre = genre
        val currentGenres = getGenres()
        if (currentGenres.isNotEmpty()) {
            it.setGenres(currentGenres)
        }
        it.status = status
        it.thumbnail_url = thumbnail_url
        it.update_strategy = update_strategy
        it.initialized = initialized
        it.memo = memo
        it.banner = banner
        it.contentRating = contentRating
        it.readingMode = readingMode
        it.trackers = trackers
    }

    enum class ContentRating {
        Everyone,
        Teen,
        Mature,
        Adults,
    }

    enum class ReadingMode {
        RightToLeft,
        LeftToRight,
        LongStrip,
    }

    enum class Tracker {
        AniList,
        AnimePlanet,
        Bangumi,
        Comick,
        Hikka,
        Kitsu,
        MangaBaka,
        MangaUpdates,
        MyAnimeList,
        NovelUpdates,
        Shikimori,
    }

    companion object {
        const val UNKNOWN = 0
        const val ONGOING = 1
        const val COMPLETED = 2
        const val LICENSED = 3
        const val PUBLISHING_FINISHED = 4
        const val CANCELLED = 5
        const val ON_HIATUS = 6

        fun create(): SManga {
            return SMangaImpl()
        }
    }
}
