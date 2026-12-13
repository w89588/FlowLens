// The OHOS SDK still ships Material inside Flutter. Normalize its old
// drop index to the post-removal index used by onReorderItem.
import 'package:flutter/material.dart' as material;
export 'package:flutter/material.dart' hide ReorderableListView, TranslateAnimationSource;

class ReorderableListView extends material.ReorderableListView {
  ReorderableListView.builder({
    super.key,
    super.primary,
    super.scrollController,
    super.buildDefaultDragHandles,
    required super.itemBuilder,
    required super.itemCount,
    required material.ReorderCallback onReorderItem,
  }) : super.builder(
         onReorder: (from, to) => onReorderItem(from, to > from ? to - 1 : to),
       );
}
