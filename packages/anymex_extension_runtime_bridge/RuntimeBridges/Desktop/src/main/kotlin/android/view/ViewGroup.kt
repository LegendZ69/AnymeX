package android.view

open class ViewGroup : View() {
    open class LayoutParams(
        @JvmField var width: Int = 0,
        @JvmField var height: Int = 0,
    ) {
        companion object {
            const val MATCH_PARENT = -1
            const val WRAP_CONTENT = -2
            const val FILL_PARENT = -1
        }
    }
}
