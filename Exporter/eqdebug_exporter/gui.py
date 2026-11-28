"""A small window for the exporter, in EqUpdater's dark palette.

Everything it does is also available from the command line (see cli.py). It
reads SavedVariables as data, never runs them, and only writes into the output
folder you choose.
"""
from __future__ import annotations

import tkinter as tk
from pathlib import Path
from tkinter import filedialog, messagebox

from . import __version__, luadata, report
from .compare import compare, format_comparison, report_from_zip
from .discover import SavedFile, find_saved_variables, find_wow_dirs, open_in_file_manager
from .zipio import UnsafeArchive, extract, read_report_files, validate_zip, write_zip

BG = "#06132d"
PANEL = "#081a35"
PANEL_ALT = "#0b2142"
BORDER = "#18385f"
HOVER = "#54739b"
FG = "#ffffff"
DIM = "#8a96ad"
ACCENT = "#d4b43c"
DISABLED = "#738199"
FONT = ("Segoe UI", 9)
MONO = ("Consolas", 9)


class Flat(tk.Button):
    def __init__(self, master, text, command, width=14):
        super().__init__(master, text=text, command=command, width=width, bg=PANEL, fg=FG, activebackground=PANEL_ALT,
                         activeforeground=FG, relief="flat", bd=0, highlightthickness=1, highlightbackground=BORDER,
                         highlightcolor=ACCENT, font=FONT, cursor="hand2", disabledforeground=DISABLED, pady=3)
        self.bind("<Enter>", lambda e: self.configure(highlightbackground=HOVER) if str(self["state"]) != "disabled" else None)
        self.bind("<Leave>", lambda e: self.configure(highlightbackground=BORDER))


class App(tk.Tk):
    def __init__(self):
        super().__init__()
        self.title("EqDebug Exporter " + __version__)
        self.configure(bg=BG)
        self.geometry("820x540")
        self.minsize(700, 440)
        self.files: list[SavedFile] = []
        self.items: list[dict] = []
        self.db: dict | None = None
        self.out_dir = Path.home() / "Documents" / "EqDebug Reports"
        self.last_zip: Path | None = None
        self._build()
        self.after(100, self.detect)

    # [[ layout ]]

    def _build(self):
        top = tk.Frame(self, bg=BG)
        top.pack(fill="x", padx=10, pady=(10, 6))
        tk.Label(top, text="WoW folder", bg=BG, fg=DIM, font=FONT).pack(side="left")
        self.wow = tk.StringVar()
        e = tk.Entry(top, textvariable=self.wow, bg=PANEL, fg=FG, insertbackground=FG, relief="flat", highlightthickness=1,
                     highlightbackground=BORDER, highlightcolor=ACCENT, font=FONT)
        e.pack(side="left", fill="x", expand=True, padx=8, ipady=3)
        Flat(top, "Browse...", self.browse, 10).pack(side="left", padx=(0, 4))
        Flat(top, "Detect", self.detect, 10).pack(side="left")

        body = tk.Frame(self, bg=BG)
        body.pack(fill="both", expand=True, padx=10)
        left = tk.Frame(body, bg=BG, width=300)
        left.pack(side="left", fill="y")
        left.pack_propagate(False)
        tk.Label(left, text="SAVEDVARIABLES", bg=BG, fg=DIM, font=("Segoe UI", 8)).pack(anchor="w")
        self.file_list = self._listbox(left, 4)
        self.file_list.bind("<<ListboxSelect>>", lambda e: self.pick_file())
        tk.Button(left, text="Open file...", command=self.open_file, bg=BG, fg=ACCENT, relief="flat", bd=0, font=FONT,
                  activebackground=BG, activeforeground=FG, cursor="hand2").pack(anchor="w", pady=(2, 8))
        tk.Label(left, text="REPORTS AND SESSIONS", bg=BG, fg=DIM, font=("Segoe UI", 8)).pack(anchor="w")
        self.item_list = self._listbox(left, 10, expand=True)
        self.item_list.bind("<<ListboxSelect>>", lambda e: self.show_item())

        right = tk.Frame(body, bg=BG)
        right.pack(side="left", fill="both", expand=True, padx=(10, 0))
        tk.Label(right, text="SUMMARY", bg=BG, fg=DIM, font=("Segoe UI", 8)).pack(anchor="w")
        self.text = tk.Text(right, bg=PANEL, fg=FG, insertbackground=FG, relief="flat", wrap="word", font=MONO,
                            highlightthickness=1, highlightbackground=BORDER, state="disabled")
        self.text.pack(fill="both", expand=True)

        bar = tk.Frame(self, bg=BG)
        bar.pack(fill="x", padx=10, pady=8)
        self.btn_export = Flat(bar, "Export ZIP", self.export, 14)
        self.btn_export.pack(side="left")
        Flat(bar, "Open folder", self.open_folder, 12).pack(side="left", padx=4)
        Flat(bar, "Open ZIP...", self.open_zip, 12).pack(side="left")
        Flat(bar, "Compare...", self.compare, 12).pack(side="left", padx=4)
        Flat(bar, "Output...", self.choose_output, 10).pack(side="left")
        self.status = tk.Label(bar, text="", bg=BG, fg=DIM, font=FONT, anchor="e")
        self.status.pack(side="right", fill="x", expand=True)

    def _listbox(self, parent, height, expand=False):
        lb = tk.Listbox(parent, height=height, bg=PANEL, fg=FG, selectbackground=PANEL_ALT, selectforeground=ACCENT, relief="flat",
                        highlightthickness=1, highlightbackground=BORDER, activestyle="none", font=FONT, exportselection=False)
        lb.pack(fill="both" if expand else "x", expand=expand)
        return lb

    def say(self, text: str, error: bool = False):
        self.status.configure(text=text, fg="#e5484d" if error else DIM)

    def show(self, text: str):
        self.text.configure(state="normal")
        self.text.delete("1.0", "end")
        self.text.insert("1.0", text)
        self.text.configure(state="disabled")

    # [[ actions ]]

    def browse(self):
        d = filedialog.askdirectory(title="Choose the WoW folder")
        if d:
            self.wow.set(d)
            self.detect()

    def detect(self):
        w = self.wow.get().strip()
        dirs = find_wow_dirs([Path(w)] if w else None)
        self.files = []
        for d in dirs:
            self.files.extend(find_saved_variables(d))
            if not self.wow.get():
                self.wow.set(str(d))
        self.file_list.delete(0, "end")
        for f in self.files:
            self.file_list.insert("end", f"{f.scope}: {f.owner}")
        if self.files:
            self.file_list.selection_set(0)
            self.pick_file()
            self.say(f"Found {len(self.files)} EqDebug SavedVariables file(s).")
        else:
            self.say("No EqDebug SavedVariables found. Run /eqd export in game, then /reload.", error=False)
            self.show("Nothing found yet.\n\nIn game:\n  /eqd export\nthen /reload or log out, and press Detect.")

    def open_file(self):
        p = filedialog.askopenfilename(title="EqDebug SavedVariables", filetypes=[("Lua", "*.lua"), ("All files", "*.*")])
        if p:
            self.load(Path(p))

    def pick_file(self):
        sel = self.file_list.curselection()
        if sel and sel[0] < len(self.files):
            self.load(self.files[sel[0]].path)

    def load(self, path: Path):
        try:
            data = luadata.load(path)
            db = data.get("EqDebugDB")
            if not isinstance(db, dict):
                raise luadata.LuaParseError("the file does not contain EqDebugDB")
        except (OSError, luadata.LuaParseError) as exc:
            self.say(f"Cannot read that file: {exc}", error=True)
            return
        self.db = db
        self.items = report.sessions_in(db)
        self.item_list.delete(0, "end")
        for it in self.items:
            dur = it["duration"]
            tail = f"  {dur / 60:.0f} min" if isinstance(dur, (int, float)) else ""
            self.item_list.insert("end", f"{it['name']}{tail}")
        if self.items:
            self.item_list.selection_set(0)
            self.show_item()
        else:
            self.show("This file holds no report and no saved session.")

    def current_key(self):
        sel = self.item_list.curselection()
        return self.items[sel[0]]["key"] if sel and sel[0] < len(self.items) else None

    def show_item(self):
        key = self.current_key()
        if key is None or self.db is None:
            return
        try:
            self.show(report.summary_text(report.pick(self.db, key)))
        except (KeyError, ValueError) as exc:
            self.say(str(exc), error=True)

    def export(self):
        key = self.current_key()
        if key is None or self.db is None:
            self.say("Choose a report or session first.", error=True)
            return
        try:
            rep = report.pick(self.db, key)
            path = write_zip(self.out_dir / report.default_zip_name(rep), report.render_files(rep))
            problems = validate_zip(path)
        except (KeyError, ValueError, OSError) as exc:
            self.say(f"Export failed: {exc}", error=True)
            return
        self.last_zip = path
        if problems:
            self.say("Written, but it does not validate: " + "; ".join(problems), error=True)
        else:
            self.say(f"Saved {path.name}")

    def open_folder(self):
        self.out_dir.mkdir(parents=True, exist_ok=True)
        if not open_in_file_manager(self.out_dir):
            self.say(f"Could not open {self.out_dir}", error=True)

    def choose_output(self):
        d = filedialog.askdirectory(title="Output folder", initialdir=str(self.out_dir))
        if d:
            self.out_dir = Path(d)
            self.say(f"Output folder: {d}")

    def open_zip(self):
        p = filedialog.askopenfilename(title="EqDebug report", filetypes=[("ZIP", "*.zip")], initialdir=str(self.out_dir))
        if not p:
            return
        problems = validate_zip(p)
        if problems:
            self.show("This archive is not a valid EqDebug report:\n\n- " + "\n- ".join(problems))
            self.say("Invalid report", error=True)
            return
        text = read_report_files(p)["summary.txt"].decode("utf-8")
        self.show(text)
        self.say("Valid report.")
        if messagebox.askyesno("Extract", "Extract this report into a folder next to it?"):
            try:
                dest = Path(p).with_suffix("")
                extract(p, dest)
                self.say(f"Extracted to {dest}")
            except (UnsafeArchive, OSError) as exc:
                self.say(f"Extraction refused: {exc}", error=True)

    def compare(self):
        a = filedialog.askopenfilename(title="Baseline report (A)", filetypes=[("ZIP", "*.zip")], initialdir=str(self.out_dir))
        if not a:
            return
        b = filedialog.askopenfilename(title="Report to compare (B)", filetypes=[("ZIP", "*.zip")], initialdir=str(self.out_dir))
        if not b:
            return
        try:
            self.show(format_comparison(compare(report_from_zip(a), report_from_zip(b))))
            self.say("Comparison shown.")
        except (UnsafeArchive, ValueError, OSError) as exc:
            self.say(f"Cannot compare: {exc}", error=True)


def run() -> int:
    app = App()
    app.mainloop()
    return 0
