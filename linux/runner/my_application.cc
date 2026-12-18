#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif
#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#endif

#include "flutter/generated_plugin_registrant.h"

namespace {

// 原生 GTK 窗口辅助通道：
// - getWindowState / isWindowFitted：常规适配能力（检测平铺态与 Wayland 后端，需长期保留）
// - setViewMarginNudge：Wayland 托盘恢复黑屏临时绕过（待 Flutter 稳定版包含 #197829 后移除）
constexpr char kLinuxWindowChannelName[] = "myune_music/linux_window";

constexpr int kFittedWindowStates =
    GDK_WINDOW_STATE_MAXIMIZED | GDK_WINDOW_STATE_FULLSCREEN |
    GDK_WINDOW_STATE_TILED | GDK_WINDOW_STATE_TOP_TILED |
    GDK_WINDOW_STATE_RIGHT_TILED | GDK_WINDOW_STATE_BOTTOM_TILED |
    GDK_WINDOW_STATE_LEFT_TILED;

}  // namespace

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  GtkWidget* window;
  GtkWidget* view;
  FlMethodChannel* linux_window_channel;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static gboolean is_window_fitted(GtkWidget* window) {
  if (!window || !GTK_IS_WIDGET(window)) {
    return FALSE;
  }
  GdkWindow* gdk_window = gtk_widget_get_window(window);
  if (!gdk_window) {
    return FALSE;
  }
  return (gdk_window_get_state(gdk_window) & kFittedWindowStates) != 0;
}

static gboolean is_wayland_window(GtkWidget* window) {
#ifdef GDK_WINDOWING_WAYLAND
  if (!window || !GTK_IS_WIDGET(window)) {
    return FALSE;
  }
  GdkDisplay* display = gtk_widget_get_display(window);
  return display && GDK_IS_WAYLAND_DISPLAY(display);
#else
  (void)window;
  return FALSE;
#endif
}

// TODO: 临时方案，等 Flutter 稳定版包含 PR #197829 后移除（3.50.3 尚未合入）
// 对应 issue #197519 / #196863；原 PR #196862 已关闭并被
// https://github.com/flutter/flutter/pull/197829 替代（目前仅进入 master/beta）。
static gboolean set_view_margin_nudge(GtkWidget* view, gboolean enabled) {
  if (!view || !GTK_IS_WIDGET(view)) {
    return FALSE;
  }
  if (!enabled) {
    gtk_widget_set_margin_end(view, 0);
    gtk_widget_set_margin_bottom(view, 0);
    return TRUE;
  }
  if (!gtk_widget_get_visible(view) || !gtk_widget_get_mapped(view)) {
    return FALSE;
  }

  GtkAllocation allocation = {};
  gtk_widget_get_allocation(view, &allocation);
  if (allocation.width <= 1 || allocation.height <= 1) {
    return FALSE;
  }

  gint min_width = -1;
  gint min_height = -1;
  gtk_widget_get_size_request(view, &min_width, &min_height);

  const gint effective_min_width = min_width > 0 ? min_width : 1;
  const gint effective_min_height = min_height > 0 ? min_height : 1;

  gtk_widget_set_margin_end(view, 0);
  gtk_widget_set_margin_bottom(view, 0);

  if (allocation.width > effective_min_width + 1) {
    gtk_widget_set_margin_end(view, 1);
    return TRUE;
  }
  if (allocation.height > effective_min_height + 1) {
    gtk_widget_set_margin_bottom(view, 1);
    return TRUE;
  }
  gtk_widget_set_margin_end(view, 1);
  return TRUE;
}

static void linux_window_method_call_cb(FlMethodChannel* channel,
                                        FlMethodCall* method_call,
                                        gpointer user_data) {
  (void)channel;
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  g_autoptr(FlMethodResponse) response = nullptr;

  if (g_strcmp0(method, "getWindowState") == 0) {
    g_autoptr(FlValue) result = fl_value_new_map();
    fl_value_set_string_take(result, "isFitted",
                             fl_value_new_bool(is_window_fitted(self->window)));
    fl_value_set_string_take(
        result, "isWayland",
        fl_value_new_bool(is_wayland_window(self->window)));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (g_strcmp0(method, "isWindowFitted") == 0) {
    g_autoptr(FlValue) result =
        fl_value_new_bool(is_window_fitted(self->window));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (g_strcmp0(method, "setViewMarginNudge") == 0) {
    FlValue* args = fl_method_call_get_args(method_call);
    gboolean enabled = FALSE;
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_BOOL) {
      enabled = fl_value_get_bool(args);
    }
    const gboolean applied = set_view_margin_nudge(self->view, enabled);
    g_autoptr(FlValue) result = fl_value_new_bool(applied);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }

  fl_method_call_respond(method_call, response, nullptr);
}

static void attach_tracked_widget(GtkWidget** slot, GtkWidget* widget) {
  if (*slot != nullptr) {
    g_object_remove_weak_pointer(G_OBJECT(*slot),
                                 reinterpret_cast<gpointer*>(slot));
    *slot = nullptr;
  }
  if (widget != nullptr) {
    *slot = widget;
    g_object_add_weak_pointer(G_OBJECT(*slot),
                              reinterpret_cast<gpointer*>(slot));
  }
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland assume the header bar will work (may need changing
  // if future cases occur).
  gboolean use_header_bar = TRUE;
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
    }
  }
#endif
  gtk_window_set_title(window, "myune_music");
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    // 应用始终使用自定义标题栏（TitleBarStyle.hidden），启动时不先显示原生
    // GtkHeaderBar，减少随后隐藏标题栏触发的启动期额外 size-allocate
    gtk_header_bar_set_title(header_bar, "myune_music");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  }

  gtk_window_set_default_size(window, 1150, 620);
  gtk_widget_show(GTK_WIDGET(window));

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_enable_impeller(project, FALSE);
  fl_dart_project_set_dart_entrypoint_arguments(project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  attach_tracked_widget(&self->window, GTK_WIDGET(window));
  attach_tracked_widget(&self->view, GTK_WIDGET(view));
  if (self->linux_window_channel != nullptr) {
    fl_method_channel_set_method_call_handler(self->linux_window_channel,
                                              nullptr, nullptr, nullptr);
    g_clear_object(&self->linux_window_channel);
  }
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->linux_window_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      kLinuxWindowChannelName, FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      self->linux_window_channel, linux_window_method_call_cb, self, nullptr);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application, gchar*** arguments, int* exit_status) {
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
  //MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  //MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  if (self->linux_window_channel != nullptr) {
    fl_method_channel_set_method_call_handler(self->linux_window_channel,
                                              nullptr, nullptr, nullptr);
    g_clear_object(&self->linux_window_channel);
  }
  attach_tracked_widget(&self->view, nullptr);
  attach_tracked_widget(&self->window, nullptr);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line = my_application_local_command_line;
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
                                     "application-id", APPLICATION_ID,
                                     "flags", G_APPLICATION_NON_UNIQUE,
                                     nullptr));
}
