package android.content.pm

import android.os.Bundle
import java.io.File

class PackageManager {

    private val packages = mutableMapOf<String, PackageInfo>()

    fun registerPackage(info: PackageInfo) {
        packages[info.packageName] = info
    }

    fun getPackageInfo(packageName: String, flags: Int): PackageInfo =
        packages[packageName] ?: PackageInfo().apply { this.packageName = packageName }

    fun getApplicationInfo(packageName: String, flags: Int): ApplicationInfo =
        getPackageInfo(packageName, flags).applicationInfo ?: ApplicationInfo().apply {
            this.packageName = packageName
            sourceDir = System.getProperty("user.home")
        }

    fun getInstalledPackages(flags: Int): List<PackageInfo> = packages.values.toList()

    fun getLaunchIntentForPackage(packageName: String): Any? = null

    fun queryIntentActivities(intent: Any?, flags: Int): List<ResolveInfo> = emptyList()

    fun getApplicationLabel(info: ApplicationInfo): CharSequence = info.packageName
}

class PackageInfo {
    @JvmField var packageName: String = ""
    @JvmField var versionName: String? = null
    @JvmField var versionCode: Int = 0
    @JvmField var applicationInfo: ApplicationInfo? = null
    @JvmField var signatures: Array<Signature>? = null
    @JvmField var sourceDir: String? = null
}

class ApplicationInfo {
    companion object {
        private fun defaultDataDir(): String {
            val dir = File(System.getProperty("user.home"), "Documents/AnymeX/ExtensionData")
            if (!dir.exists()) {
                try { dir.mkdirs() } catch (_: Throwable) {}
            }
            return dir.absolutePath
        }
    }

    @JvmField var packageName: String = ""
    @JvmField var sourceDir: String? = null
    @JvmField var publicSourceDir: String? = null
    @JvmField var dataDir: String? = defaultDataDir()
    @JvmField var metaData: Bundle? = null
    @JvmField var uid: Int = 1000
    @JvmField var targetSdkVersion: Int = 33
    @JvmField var minSdkVersion: Int = 21
    @JvmField var flags: Int = 0

    fun loadIcon(pm: PackageManager): Any? = null
    fun loadLabel(pm: PackageManager): CharSequence = packageName
}

class Signature(val toByteArray: ByteArray)

class ResolveInfo {
    @JvmField var activityInfo: Any? = null
    @JvmField var resolvePackageName: String? = null
}
