/* Headless check of fr-dnd-gvfs.c: mount the archive, take the root, build the drag content, read it as
 * text/uri-list and copy what it names - what the file manager does on drop. Usage: dnd-test ARCHIVE OUTDIR */
#include <gtk/gtk.h>
#include "fr-dnd-gvfs.h"
static void got (GObject *src, GAsyncResult *res, gpointer loop) {
	GError *e = NULL;
	GInputStream *in = gdk_content_provider_write_mime_type_finish (GDK_CONTENT_PROVIDER (src), res, &e) ? NULL : NULL;
	(void) in; if (e) { g_printerr ("write: %s\n", e->message); exit (1); }
	g_main_loop_quit (loop);
}
int main (int argc, char **argv) {
	gtk_init ();
	GError *e = NULL;
	FrDndMount *m = fr_dnd_mount_new ();
	GFile *arch = g_file_new_for_commandline_arg (argv[1]);
	gint64 t0 = g_get_monotonic_time ();
	fr_dnd_mount_set_archive (m, arch);
	GFile *root = fr_dnd_mount_get_root (m, &e);
	if (!root) { g_printerr ("root: %s\n", e->message); return 1; }
	g_print ("%9.6f  mounted: %s\n", (g_get_monotonic_time () - t0) / 1e6, g_file_get_uri (root));
	GList *paths = NULL; paths = g_list_append (paths, "/d/"); paths = g_list_append (paths, "/a.txt");
	GdkContentProvider *p = fr_dnd_content_for_paths (root, paths);
	GOutputStream *out = g_memory_output_stream_new_resizable ();
	GMainLoop *loop = g_main_loop_new (NULL, FALSE);
	gdk_content_provider_write_mime_type_async (p, "text/uri-list", out, G_PRIORITY_DEFAULT, NULL, got, loop);
	g_main_loop_run (loop);
	g_output_stream_write (out, "", 1, NULL, NULL); g_output_stream_close (out, NULL, NULL);
	char *uris = g_memory_output_stream_get_data (G_MEMORY_OUTPUT_STREAM (out));
	g_print ("text/uri-list:\n%s", uris);
	char **l = g_uri_list_extract_uris (uris);
	for (int i = 0; l[i]; i++) {
		GFile *src = g_file_new_for_uri (l[i]);
		GFile *dst = g_file_new_build_filename (argv[2], g_file_get_basename (src), NULL);
		GFileInfo *fi = g_file_query_info (src, "standard::type", 0, NULL, &e);
		if (!fi) { g_printerr ("query %s: %s\n", l[i], e->message); return 1; }
		if (g_file_info_get_file_type (fi) == G_FILE_TYPE_DIRECTORY) { g_file_make_directory (dst, NULL, NULL); g_print ("folder %s - ok\n", l[i]); continue; }
		if (!g_file_copy (src, dst, G_FILE_COPY_OVERWRITE, NULL, NULL, NULL, &e)) { g_printerr ("copy: %s\n", e->message); return 1; }
		g_print ("copied %s\n", g_file_get_path (dst));
	}
	fr_dnd_mount_free (m);
	GMainContext *c = g_main_context_default (); for (int i = 0; i < 50; i++) { g_main_context_iteration (c, FALSE); g_usleep (20000); }
	return 0;
}
