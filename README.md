# file-roller-dnd

Drag files out of an archive in **File Roller** (GNOME Archive Manager) and drop them into **Files** (Nautilus) on
Ubuntu - the extraction happens **when you release the mouse button**, with Nautilus's own progress and
"Replace file?" dialogs. Plus **7z** support in the GVFS archive backend.

## Why

Since the GTK4 port (File Roller 43/44, 2022) dragging files out of an archive does nothing: the old code relied on
XDS (XdndDirectSave), an X11-only protocol, and was commented out ([GNOME file-roller#4][fr4], open since 2018).
Nautilus 46 is GTK4 too, so older archivers (Engrampa) cannot drop into it either.

## How

File Roller mounts the opened archive with the GVFS archive backend (`archive://`) and a drag offers the locations of
the selected entries **inside that mount** (`GdkFileList` and `text/uri-list`). While the pointer is over a folder,
Nautilus reads only these locations; on release it copies the files itself. Nothing is extracted in advance.

* `patches/file-roller/dnd-gvfs.patch` - the drag source (files and folders, multiple selection kept), the mount
  (remounted after the archive changes, unmounted when it is closed), a message for encrypted entries and archives
  the backend cannot open.
* `patches/gvfs/archive-seek-callback.patch` - the GVFS archive backend gives libarchive a seek callback, so formats
  with the index at the end (7z) mount instead of failing with "Current client reader does not support seeking a
  device".

## Build and install (Ubuntu 24.04)

```
sudo apt install dpkg-dev devscripts quilt
bin/frdnd.pl build file-roller      # prints the build dependencies it lacks, if any
bin/frdnd.pl build gvfs
```

Each build downloads Ubuntu's source from Launchpad, checks it against the SHA-256 sums of the `.dsc`, writes
`changes.txt` (what Ubuntu changed since the last build - read it), applies the patches, builds the `.deb` files and
prints the `sudo apt install ...` command. Versions get a `+dnd1` suffix.

`sudo apt-mark hold file-roller` keeps Ubuntu from replacing it. GVFS gets security updates often - do not hold it;
use the watcher instead:

```
mkdir -p ~/.local/share/file-roller-dnd && ln -s "$PWD" ~/.local/share/file-roller-dnd/repo
cp contrib/systemd/frdnd-watch.* ~/.config/systemd/user/ && systemctl --user enable --now frdnd-watch.timer
```

Daily it checks whether Ubuntu updated File Roller or GVFS; if so it rebuilds with the patches and sends the
summary, the report path and the install command to Telegram (`~/.config/file-roller-dnd/telegram.conf`, mode 0600:
`token = ...`, `chat_id = ...`).

## Test

`test/run.sh PATCHED_FILE_ROLLER_SOURCE_TREE` - headless: mounts a zip, a tar.gz and a 7z, builds the drag content,
reads it as `text/uri-list` and copies what it names, as Nautilus does on drop.

## Limits

* Encrypted archives: the GVFS backend cannot ask for a password - use Extract.
* Only the file list is a drag source, not the folder tree on the left.

## License

GNU GPL version 2 or later, as File Roller and GVFS (`LICENSE`).

[fr4]: https://gitlab.gnome.org/GNOME/file-roller/-/issues/4
