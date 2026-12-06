# chat-sync-for-claude-desktop

Keep your Claude Code chats **and their sidebar groups** the same across every account you use in the Claude desktop app on Windows.

If you use more than one account in the Claude desktop app (for example a work account and a personal one), each account has its own chat list and its own groups. This tool copies them across, so whichever account you open, your chats are there, filed in the same groups, in the same order.

> **Not affiliated with or endorsed by Anthropic.** "Claude" is a trademark of Anthropic. This is an independent community tool.

## What it does

Each time you run it:

1. **Asks to close Claude for a moment.** The app keeps your groups in memory and would overwrite the changes otherwise. Any chat that is still working will stop, so run it when nothing is in progress.
2. **Makes a backup** of your chat lists, app settings and the app's local storage in `%USERPROFILE%\ClaudeChatSync\backups` (the last 15 runs are kept).
3. **Syncs chats.** Every chat appears in every account. If a chat differs between accounts, the newest version wins. A chat you deleted in one account is deleted in all of them.
4. **Syncs groups.** It looks at what you changed since the last sync and combines the changes:
   - groups you created in any account are added everywhere
   - groups you renamed or deleted in the account you were using are renamed or deleted everywhere
   - chats you filed, moved or took out of a group in the account you were using follow everywhere
   - every account ends up with the same groups, in the order of the account you were using

   Claude saves the groups in three places: its settings file, a copy of that in its local storage, and the sidebar's own memory (also in its local storage), which wins when you sign in to an account. The tool updates all three, and checks the result before it opens Claude again.

   Deleting, renaming and moving are taken only from the account you were using, because Claude can put an old version of the groups back in an account you were not using, and that must not count as you deleting them. If your account has more than one list (one per organization), the tool uses the one the sidebar showed last. If it can't tell which account or list you used, it only adds groups and deletes nothing.
5. **Opens Claude again.** Switch accounts, and your chats and groups are there.

Forgot to run it before switching? Run it after: new groups and chats from the account you left are still picked up. Groups you deleted, renamed or moved there are only picked up when you switch back to that account and run the tool.

Your conversations themselves are not copied: they are already stored once on your PC and shared by every account. This tool only syncs the chat *lists* and *groups* that point to them.

## Usage

Download `sync-claude-chats.cmd` and double-click it **right before you switch accounts**.

Options (run from a terminal):

| Command | What it does |
|---|---|
| `sync-claude-chats.cmd` | Sync (asks before closing Claude) |
| `sync-claude-chats.cmd -DryRun` | Show what would change, change nothing, leave Claude open |
| `sync-claude-chats.cmd -Yes` | Sync without asking before closing Claude (the window still waits for a key at the end) |

The first time, run it with `-DryRun` to see what it would do.

Windows may warn you the first time you run a `.cmd` file downloaded from the internet ("Windows protected your PC"). Read the file first if you like: it is plain text. Then choose **More info** → **Run anyway**, or right-click the file → **Properties** → tick **Unblock**.

## Requirements

- Windows 10 or 11 with Windows PowerShell 5.1 (built in)
- The Claude desktop app, with Claude Code chats in at least two accounts

macOS and Linux are not supported.

## Restoring a backup

Backups are in `%USERPROFILE%\ClaudeChatSync\backups`. Each run makes three files with the same time stamp:

- `sessions_<time>.zip`: your chat lists
- `claude_desktop_config_<time>.json`: your app settings, including groups
- `local_storage_<time>.zip`: the app's local storage, including its own copy of the groups

To restore:

1. Quit Claude completely.
2. Open the Claude data folder, usually `%LOCALAPPDATA%\Claude-Data\claude_<id>` (older installs: `%APPDATA%\Claude`).
3. Replace the `claude-code-sessions` folder with the one in the zip, `claude_desktop_config.json` with the backup copy (rename it back), and the files in `Local Storage\leveldb` with the ones in the local storage zip.
4. Start Claude.

## Limitations and risks

- **It relies on undocumented app files.** The chat list and group formats are internal to the Claude desktop app and can change in any update without notice. If that happens the tool may stop working or show an error. It always makes a backup first and never writes a settings file that isn't valid JSON.
- **It writes to the app's local storage.** To keep your groups, it records the change in the app's local storage database (a LevelDB database) the normal way that database records changes, only while Claude is closed. It reads the result back to check it, and undoes the change if anything doesn't match. If Claude still has the database open, or the tool can't read it, the groups are left alone and only chats are synced.
- **Groups are matched by name across accounts.** Two groups with the same name in one account are merged into one.
- **Group order follows the account you were using.** If you reorder groups in one account and switch without running the tool, that new order is not kept.
- **Pinned chats are not synced.** Each account keeps its own pins.
- **Change tracking starts after the first run.** The tool remembers what each account's groups looked like after the last sync, in `%USERPROFILE%\ClaudeChatSync\state.json`, to tell what you changed since. The first run has nothing to compare with, so it combines the groups of all accounts and deletes nothing.
- **A deleted chat is deleted in every account.** Its conversation file is not touched, and the backups keep the chat list as it was.
- **It syncs one PC only.** It does not move chats between computers.
- **Check the terms that apply to you.** Make sure your use of more than one account follows Anthropic's terms and your organization's policies.

## License

[MIT](LICENSE)
