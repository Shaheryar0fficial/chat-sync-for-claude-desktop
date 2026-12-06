# chat-sync-for-claude-desktop

**Keep your Claude Code chats and their sidebar groups the same in every account you use in the Claude desktop app on Windows.**

If you sign in to more than one account in the Claude desktop app (for example a work account and a personal one), each account has its own chat list and its own groups. Switch accounts and your chats seem to disappear. This tool copies them across, so whichever account you open, your chats are there, filed in the same groups.

It is a single file you double-click. No install, no admin rights, nothing sent over the internet.

> **Not affiliated with or endorsed by Anthropic.** "Claude" is a trademark of Anthropic. This is an independent community tool that works with undocumented files of the desktop app.

## Contents

- [Quick start](#quick-start)
- [Options](#options)
- [What happens when you run it](#what-happens-when-you-run-it)
- [How groups are synced](#how-groups-are-synced)
- [Files it creates](#files-it-creates)
- [Restoring a backup](#restoring-a-backup)
- [Known issue](#known-issue)
- [Limitations and risks](#limitations-and-risks)
- [Troubleshooting](#troubleshooting)
- [Requirements](#requirements)
- [Removing the tool](#removing-the-tool)
- [License](#license)

## Quick start

1. Download [`sync-claude-chats.cmd`](sync-claude-chats.cmd) (open it on GitHub, then **Download raw file**).
2. The first time, open a terminal in the download folder and do a dry run. It shows what would change and changes nothing:

   ```
   sync-claude-chats.cmd -DryRun
   ```

3. From then on, **double-click it right before you switch accounts**. It asks to close Claude, syncs, and opens Claude again.
4. Switch accounts in Claude. Your chats and groups are there.

Forgot to run it before switching? Run it after: new chats and new groups from the account you left are still picked up. Groups you deleted, renamed or moved there are not, because they are only taken from the account you are using when you run it. Make those changes again in the account you are in, then run the tool.

## Options

| Command | What it does |
|---|---|
| `sync-claude-chats.cmd` | Sync. Asks before closing Claude. |
| `sync-claude-chats.cmd -DryRun` | Show what would change. Changes nothing and leaves Claude open. |
| `sync-claude-chats.cmd -Yes` | Sync without asking before closing Claude. The window still waits for a key at the end. |

Exit code `0` means it worked (or there was nothing to do). Exit code `1` means something failed, or the chats were synced but the groups could not be; the window says which.

## What happens when you run it

1. **Closes Claude for a moment, after asking.** The app keeps your groups in memory and would overwrite the changes otherwise. A chat that is still working will stop, so run it when nothing is in progress.
2. **Makes a backup** of your chat lists, your app settings and the app's local storage (see [Files it creates](#files-it-creates)).
3. **Syncs chats.** Every chat appears in every account. If a chat differs between accounts, the newest version wins. A chat you deleted in one account is deleted in all of them.
4. **Syncs groups** (see [How groups are synced](#how-groups-are-synced)), then reads the result back to check it.
5. **Opens Claude again.**

Your conversations themselves are not copied. They are already stored once on your PC and shared by every account. The tool only syncs the chat *lists* and *groups* that point to them.

A run looks like this:

```
=== Claude chat sync ===
Chat lists found: 5
...
-- Groups --
The list you were using: 3f2a9c71/8b04d6e2 (its choices win if two accounts disagree)
  3f2a9c71/8b04d6e2: 0 groups added, 0 removed, 0 chats refiled
  c7e1508b/51ad93f0: 9 groups added, 0 removed, 0 chats refiled
  ...
Done. Now switch accounts in Claude: your chats and groups will be there.
```

Each line is one chat list, shown as the first characters of the account id and organization id.

## How groups are synced

The tool remembers what every account's groups looked like after the last sync, and looks at what changed since:

| You did this... | ...in | Result |
|---|---|---|
| Created a group | any account | Added to every account |
| Deleted or renamed a group | the account you were using | Deleted or renamed in every account |
| Filed a chat, moved it, or took it out of a group | the account you were using | The same in every account |
| Reordered groups | the account you were using | Every account gets that order |

**Why only the account you were using?** Claude can put an old version of the groups back in an account you were not using (see [Known issue](#known-issue)). If the tool treated that as you deleting groups, it would delete them everywhere. So deleting, renaming and moving are taken only from the account you were using, while new groups are taken from every account.

**Which account were you using?** The one Claude was last signed in to. If that account has more than one chat list (one per organization), the tool uses the one the sidebar showed last, or else the one with the newest chat activity. If it can't tell, it only adds groups and deletes, renames and moves nothing.

**Where Claude keeps groups.** The app saves them in three places, and the tool reads and updates all three:

1. its settings file, `claude_desktop_config.json`
2. a copy of those settings in its local storage
3. the sidebar's own memory, also in its local storage, which wins when you sign in to an account

The local storage is a LevelDB database. The tool writes to it only while Claude is closed, the same way the database records any change, reads the result back, and undoes its change if anything doesn't match.

## Files it creates

Everything goes in `%USERPROFILE%\ClaudeChatSync`:

| File | What it is |
|---|---|
| `backups\sessions_<time>.zip` | Your chat lists, before the run |
| `backups\claude_desktop_config_<time>.json` | Your app settings, including groups |
| `backups\local_storage_<time>.zip` | The app's local storage, including its copies of the groups |
| `state.json` | What every account's groups looked like after the last sync, used to tell what you changed |

The last 15 runs are kept; older backups are deleted automatically. Nothing is written anywhere else except Claude's own data folder.

## Restoring a backup

1. Quit Claude completely (also from the system tray).
2. Open the Claude data folder: usually `%LOCALAPPDATA%\Claude-Data\claude_<id>` (older installs: `%APPDATA%\Claude`).
3. Put back the files from one run (all with the same time stamp):
   - replace the `claude-code-sessions` folder with the one in `sessions_<time>.zip`
   - replace `claude_desktop_config.json` with `claude_desktop_config_<time>.json` (rename it back)
   - replace the files in `Local Storage\leveldb` with the ones in `local_storage_<time>.zip`
4. Start Claude.

## Known issue

**Claude can put an old list of groups back in the accounts you are not signed in to.** After a sync, the account you switch to shows all your groups. But when you sign in to it, Claude may save an older list of groups for your *other* accounts, so the next time you open one of those, some groups (usually the empty ones) are missing.

The tool already makes sure this never makes it delete your groups (see [How groups are synced](#how-groups-are-synced)), and your chats are not affected.

**Workaround:** run the tool once more after each account switch. It puts the missing groups back.

The cause is not confirmed yet. It looks like Claude restores the sidebar from a copy kept outside the files on your PC, possibly online. A fix is planned.

## Limitations and risks

- **It relies on undocumented app files.** The chat list and group formats are internal to the Claude desktop app and can change in any update without notice. If that happens the tool may stop working or show an error. It always makes a backup first, never writes a settings file that isn't valid JSON, and checks what it writes to the local storage.
- **Groups are matched by name across accounts.** Two groups with the same name in one account become one.
- **Group order follows the account you were using.** If you reorder groups in one account and switch without running the tool, that new order is not kept.
- **Pinned chats are not synced.** Each account keeps its own pins.
- **The first run only adds.** With nothing to compare with yet, it combines the groups of all accounts and deletes nothing. Change tracking starts after that.
- **A deleted chat is deleted in every account.** Its conversation file is not touched, and the backups keep the chat list as it was.
- **It syncs one PC only.** It does not move chats between computers.
- **Check the terms that apply to you.** Make sure your use of more than one account follows Anthropic's terms and your organization's policies.

## Troubleshooting

| Message or problem | What to do |
|---|---|
| "Windows protected your PC" when you open it | Normal for a downloaded `.cmd` file. It is plain text, so you can read it first. Then choose **More info** → **Run anyway**, or right-click the file → **Properties** → tick **Unblock**. |
| "Could not find the Claude desktop app's chat data on this PC." | Use Claude Code in the Windows desktop app at least once, then run it again. |
| "Only one account found." | Sign in to your other account once in the Claude app, then run it again. |
| "Claude's own copy of the groups could not be read" / "groups were not synced" | Claude was still running or its storage was busy. Your chats were synced and nothing in the groups was changed. Quit Claude fully (also from the system tray) and run it again. |
| "Could not tell which account you were using" | Groups were only added this time. Open Claude in the account you work in, then run it again. |
| Some groups are missing after switching accounts | See [Known issue](#known-issue): run the tool once more. |
| "Something went wrong" | Nothing is lost: the message shows where your backups are. See [Restoring a backup](#restoring-a-backup) if needed. |
| "Could not reopen Claude." | Open Claude yourself. The sync itself has finished. |

## Requirements

- Windows 10 or 11, with Windows PowerShell 5.1 (built in)
- The Claude desktop app, with Claude Code used in at least two accounts

macOS and Linux are not supported.

## Removing the tool

Delete `sync-claude-chats.cmd` and the folder `%USERPROFILE%\ClaudeChatSync` (after you no longer need the backups). Nothing else is installed.

## License

[MIT](LICENSE)
