import 'package:anymex/screens/downloads/controller/download_controller.dart';
import 'package:anymex/services/koharu/koharu_controller.dart';
import 'package:get/get.dart';

/// Permanent controller managing the collapsible global Downloads sidebar
/// drawer and aggregating live activity across [DownloadController] and
/// [KoharuController].
class DownloadsSidebarController extends GetxController {
  static DownloadsSidebarController get to =>
      Get.isRegistered<DownloadsSidebarController>()
          ? Get.find<DownloadsSidebarController>()
          : Get.put(DownloadsSidebarController(), permanent: true);

  final RxBool isOpen = false.obs;

  void open() {
    if (!isOpen.value) {
      isOpen.value = true;
    }
  }

  void close() {
    if (isOpen.value) {
      isOpen.value = false;
    }
  }

  void toggle() {
    isOpen.value = !isOpen.value;
  }

  int get activeDownloadCount {
    var count = 0;
    if (Get.isRegistered<DownloadController>()) {
      count += Get.find<DownloadController>().activeDownloadingCount;
    }
    if (Get.isRegistered<KoharuController>()) {
      count += Get.find<KoharuController>().activeTransferCount;
    }
    return count;
  }

  int get queuedDownloadCount {
    if (!Get.isRegistered<DownloadController>()) return 0;
    final dl = Get.find<DownloadController>();
    final pending =
        dl.pendingOrActiveTasks.length + dl.pendingOrActiveMangaTasks.length;
    final active = dl.activeDownloadingCount;
    return (pending - active).clamp(0, pending);
  }

  int get totalPendingOrActiveCount {
    var count = 0;
    if (Get.isRegistered<DownloadController>()) {
      final dl = Get.find<DownloadController>();
      count +=
          dl.pendingOrActiveTasks.length + dl.pendingOrActiveMangaTasks.length;
    }
    if (Get.isRegistered<KoharuController>()) {
      count += Get.find<KoharuController>().activeTransferCount;
    }
    return count;
  }

  double get totalActiveSpeed {
    var speed = 0.0;
    if (Get.isRegistered<DownloadController>()) {
      speed += Get.find<DownloadController>().totalActiveSpeed;
    }
    if (Get.isRegistered<KoharuController>()) {
      speed += Get.find<KoharuController>().totalTransferSpeed;
    }
    return speed;
  }

  bool get hasAnyItems {
    if (Get.isRegistered<DownloadController>()) {
      final dl = Get.find<DownloadController>();
      if (dl.activeTasks.isNotEmpty || dl.activeMangaTasks.isNotEmpty) {
        return true;
      }
    }
    if (Get.isRegistered<KoharuController>()) {
      if (Get.find<KoharuController>().transfers.isNotEmpty) {
        return true;
      }
    }
    return false;
  }
}
