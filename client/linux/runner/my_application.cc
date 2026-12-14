#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#include <cstring>
#include <unistd.h>

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Keep credentials and file contents in the Dart/Go layers. The channel
// returns only a path chosen interactively by the local desktop user.
static void file_selected(GtkNativeDialog* dialog, gint response, gpointer data) {
  FlMethodCall* call = FL_METHOD_CALL(data);
  g_autofree gchar* path = response == GTK_RESPONSE_ACCEPT
      ? gtk_file_chooser_get_filename(GTK_FILE_CHOOSER(dialog)) : nullptr;
  g_autoptr(FlValue) result = path ? fl_value_new_string(path) : nullptr;
  fl_method_call_respond_success(call, result, nullptr);
  g_object_unref(call);
  g_object_unref(dialog);
}

static void handle_method(FlMethodChannel*, FlMethodCall* call, gpointer data) {
  GtkWindow* window = GTK_WINDOW(data);
  const char* method = fl_method_call_get_name(call);
  if (strcmp(method, "focusWindow") == 0) {
    gtk_window_present(window);
  } else if (strcmp(method, "closeWindow") == 0) {
    fl_method_call_respond_success(call, nullptr, nullptr);
    gtk_window_close(window);
    return;
  } else if (strcmp(method, "openReleasePage") == 0) {
    if (!gtk_show_uri_on_window(window, "https://github.com/w89588/FlowLens/releases/latest",
                                GDK_CURRENT_TIME, nullptr)) {
      fl_method_call_respond_error(call, "browser", "无法打开浏览器", nullptr, nullptr);
      return;
    }
  } else {
    const bool save = strcmp(method, "saveDownload") == 0;
    const char* patterns = nullptr;
    if (strcmp(method, "openAdb") == 0) patterns = "adb";
    if (strcmp(method, "openHdc") == 0) patterns = "hdc";
    if (strcmp(method, "openProfile") == 0) patterns = "*.yml;*.yaml;*.json";
    if (strcmp(method, "openPem") == 0) patterns = "*.pem;*.crt;*.key";
    if (strcmp(method, "openNodeQr") == 0) patterns = "*.png;*.jpeg;*.jpg";
    if (strcmp(method, "openArchive") == 0) patterns = "*.har;*.json";
    if (strcmp(method, "openBackup") == 0) patterns = "*";
    if (!save && !patterns) {
      fl_method_call_respond_not_implemented(call, nullptr);
      return;
    }
    GtkFileChooserNative* dialog = gtk_file_chooser_native_new(
        save ? "另存为新文件" : "选择文件", window,
        save ? GTK_FILE_CHOOSER_ACTION_SAVE : GTK_FILE_CHOOSER_ACTION_OPEN,
        save ? "保存" : "打开", "取消");
    GtkFileChooser* picker = GTK_FILE_CHOOSER(dialog);
    gtk_file_chooser_set_local_only(picker, TRUE);
    if (save) {
      gtk_file_chooser_set_current_name(picker,
          fl_value_get_string(fl_method_call_get_args(call)));
    } else {
      GtkFileFilter* filter = gtk_file_filter_new();
      gtk_file_filter_set_name(filter, patterns);
      g_auto(GStrv) parts = g_strsplit(patterns, ";", -1);
      for (int i = 0; parts[i]; ++i) gtk_file_filter_add_pattern(filter, parts[i]);
      gtk_file_chooser_add_filter(picker, filter);
      if (strcmp(patterns, "*") != 0) {
        GtkFileFilter* all = gtk_file_filter_new();
        gtk_file_filter_set_name(all, "全部文件");
        gtk_file_filter_add_pattern(all, "*");
        gtk_file_chooser_add_filter(picker, all);
      }
    }
    gtk_native_dialog_set_modal(GTK_NATIVE_DIALOG(dialog), TRUE);
    g_signal_connect(dialog, "response", G_CALLBACK(file_selected), g_object_ref(call));
    gtk_native_dialog_show(GTK_NATIVE_DIALOG(dialog));
    return;
  }
  fl_method_call_respond_success(call, nullptr, nullptr);
}

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  gtk_window_set_default_size(window, 1280, 720);

  // If you want to use a header bar, uncomment the following lines.
  // Header bars are commonly used in GNOME based desktop environments and
  // allow additional widgets to be added to the title bar.
  // See https://docs.gtk.org/gtk3/class.HeaderBar.html
  // GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
  // gtk_widget_show(GTK_WIDGET(header_bar));
  // gtk_header_bar_set_show_close_button(header_bar, TRUE);
  // gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));

  const bool capture = self->dart_entrypoint_arguments[0] &&
      strcmp(self->dart_entrypoint_arguments[0], "--capture") == 0;
  gtk_window_set_title(window, capture ? "流镜 FlowLens · 抓包工作台" : "流镜 FlowLens");
  g_autofree gchar* exe = g_file_read_link("/proc/self/exe", nullptr);
  if (exe) {
    g_autofree gchar* root = g_path_get_dirname(exe);
    g_autofree gchar* icon = g_build_filename(root, "docs", "images", "logo.png", nullptr);
    gtk_window_set_icon_from_file(window, icon, nullptr);
  }

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "dev.flowlens/core", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, handle_method, window, nullptr);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
