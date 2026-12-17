"""`python -m glide_win` starts Glide. `python -m glide_win mcp` runs the MCP tool server for Claude Code or Codex."""
import sys


def main():
    if sys.platform != "win32":
        sys.exit("Glide for Windows runs on Windows only.")
    if sys.argv[1:2] == ["mcp"]:
        from . import mcp
        mcp.main()
        return
    import tkinter as tk
    from . import winput
    from .ui import App
    winput.dpi_aware()
    root = tk.Tk()
    App(root)
    root.mainloop()


if __name__ == "__main__":
    main()
