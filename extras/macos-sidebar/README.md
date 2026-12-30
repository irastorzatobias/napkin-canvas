# Sidebar for macOS

A small Swift app that docks a sidebar to the Napkin Canvas window and groups boards into sections.
It is separate from the main program: nothing in `pkg/` depends on it, and it does not change how boards are stored.
Its labels are in Spanish.

<img src="sidebar.png" width="300" alt="The sidebar with two sections, and two boards showing their designs">

```
~/Napkin/
  Website/        a section
    Landing/      a board (a folder of .html files)
  Notes/          a board without a section, because it has .html files itself
```

A folder in `~/Napkin` that has `.html` files is a board, listed under **Sin sección**; its subfolders (`img`, `fonts`)
are its assets and are not listed. Any other folder there is a section.

- `Cmd+B` shows and hides the sidebar while Napkin is in front. With an element of a design selected, it stays bold.
- Click a board to open it in a tab. Sections collapse, and remember it.
- The arrow of a board lists its designs. Click one to open its board and go to it (`artboard.reveal`; with an older
  Napkin only the board opens). Its menu exports it, opens it in the browser or shows it in Finder.
- Create, rename and delete sections and boards. Deleting asks first and moves the folder to the Trash.
- Two boards in the same place never show the same name: the second one gets a number.
- Each board shows a thumbnail of its first design (`napkin shot`, kept in `~/Library/Caches/local.napkin.disenos`) and
  how many designs it has.
- Export the board in front, or one design of it, as a PDF (`napkin pdf`), or open a design in the default browser.
  The menu of each board does the same for any board, without opening it.

## Build

You need the Xcode command line tools, macOS 15 or later, and Napkin Canvas in `/Applications`.

```bash
extras/macos-sidebar/build.sh       # writes ~/Applications/Diseños.app
open ~/Applications/Diseños.app     # opens Napkin Canvas too, if it is not running
```

Boards are read from `~/Napkin`. To use another folder:

```bash
defaults write local.napkin.disenos carpeta /full/path
```

## Good to know

- With no room beside the window, the sidebar floats over the left of the board, below Napkin's own controls. It folds
  when you click the board; the button under those controls brings it back.
- Renaming a board that has been opened changes only its label in the sidebar (kept in `.nombres.json`), not the
  folder, so its tab keeps the folder name.
- A board that is open in Napkin is deleted only once its tab is closed. A write to an open board
  creates its folder again.
- It asks `127.0.0.1:4318` which board is in front, so it follows the first window only.
- It starts Napkin with `NAPKIN_NO_UPDATE_CHECK=1`. Use **Check for Updates…** in the app menu to update.
