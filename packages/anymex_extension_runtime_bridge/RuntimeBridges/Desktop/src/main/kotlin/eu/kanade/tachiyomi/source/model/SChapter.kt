@file:Suppress("PropertyName")

package eu.kanade.tachiyomi.source.model

import java.io.Serializable

interface SChapter : Serializable {

    var url: String

    var name: String

    var date_upload: Long

    var chapter_number: Float

    var scanlator: String?

    var memo: kotlinx.serialization.json.JsonObject?

    var thumbnail: Thumbnail?
        get() = null
        set(_) {}

    var hasMusic: Boolean
        get() = false
        set(_) {}

    fun getScanlators(): List<String> {
        if (scanlator.isNullOrBlank()) return emptyList()
        return scanlator?.split(",")?.map { it.trim() }?.filterNot { it.isBlank() }?.distinct() ?: emptyList()
    }

    fun setScanlators(scanlators: List<String>?) {
        scanlator = scanlators?.map { it.trim() }?.filterNot { it.isBlank() }?.distinct()?.takeIf { it.isNotEmpty() }?.joinToString(", ")
    }

    fun copyFrom(other: SChapter) {
        name = other.name
        url = other.url
        date_upload = other.date_upload
        chapter_number = other.chapter_number
        scanlator = other.scanlator
        val otherScanlators = other.getScanlators()
        if (otherScanlators.isNotEmpty()) {
            setScanlators(otherScanlators)
        }
        memo = other.memo
        thumbnail = other.thumbnail
        hasMusic = other.hasMusic
    }

    data class Thumbnail(
        val url: String,
        val aspectRatio: Double = 0.0,
    ) : Serializable

    companion object {
        fun create(): SChapter {
            return SChapterImpl()
        }
    }
}
