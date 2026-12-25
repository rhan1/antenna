package android.util

/** Android's two small maps, working, because the library's track selector keeps its settings in them. */
open class SparseBooleanArray(@Suppress("UNUSED_PARAMETER") capacity: Int = 0) : Cloneable {
    constructor() : this(0)
    private val map = java.util.TreeMap<Int, Boolean>()
    public override fun clone(): SparseBooleanArray = SparseBooleanArray(0).also { it.map.putAll(map) }
    fun get(key: Int): Boolean = get(key, false)
    fun get(key: Int, default: Boolean): Boolean = map[key] ?: default
    fun put(key: Int, value: Boolean) { map[key] = value }
    fun append(key: Int, value: Boolean) = put(key, value)
    fun delete(key: Int) { map.remove(key) }
    fun size(): Int = map.size
    fun keyAt(index: Int): Int = map.keys.elementAt(index)
    fun valueAt(index: Int): Boolean = map.values.elementAt(index)
    fun indexOfKey(key: Int): Int = map.keys.indexOf(key)
    fun clear() = map.clear()
}

open class SparseArray<E>(@Suppress("UNUSED_PARAMETER") capacity: Int = 0) : Cloneable {
    constructor() : this(0)
    private val map = java.util.TreeMap<Int, E>()
    public override fun clone(): SparseArray<E> = SparseArray<E>(0).also { it.map.putAll(map) }
    fun get(key: Int): E? = map[key]
    fun get(key: Int, default: E?): E? = map[key] ?: default
    fun put(key: Int, value: E) { map[key] = value }
    fun append(key: Int, value: E) = put(key, value)
    fun delete(key: Int) { map.remove(key) }
    fun remove(key: Int) = delete(key)
    fun size(): Int = map.size
    fun keyAt(index: Int): Int = map.keys.elementAt(index)
    fun valueAt(index: Int): E = map.values.elementAt(index)
    fun indexOfKey(key: Int): Int = map.keys.indexOf(key)
    fun clear() = map.clear()
}
