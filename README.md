# chat-sync-for-claude-desktop

Keep your Claude Code chats **and their sidebar groups** the same across every account you use in the Claude desktop app on Windows.

If you use more than one account in the Claude desktop app (for example a work account and a personal one), each account has its own chat list and its own groups. This tool copies them across, so whichever account you open, your chats are there, filed in the same groups, in the same order.

> **Not affiliated with or endorsed by Anthropic.** "Claude" is a trademark of Anthropic. This is an independent community tool.

## What it does

Each time you run it:

1. **Asks to close Claude for a moment.** The app keeps your groups in memory and would overwrite the changes otherwise. Any chat that is still working will stop, so run it when nothing is in progress.
2. **Makes a backup** of your chat lists and app settings in `%USERPROFILE%\ClaudeChatSync\backups` (the last 15 runs are kept).
3. **Syncs chats.** Every chat appears in every account. If a chat differs between accounts, the newest version wins. A chat you deleted in one account is deleted in all of them.
4. **Syncs groups** from the account you were just using:
   - groups you created are added everywhere, in the same order
   - chats are filed into the same groups
   - groups you renamed or deleted are renamed or deleted everywhere
   - groups that exist only in another account are kept (they go last)
5. **Opens Claude again.** Switch accounts, and your chats and groups are there.

Your conversations themselves are not copied: they are already stored once on your PC and shared by every account. This tool only syncs the chat *lists* and *groups* that point to them.

## Usage

Download `sync-claude-chats.cmd` and double-click it **right before you switch accounts**.

Options (run from a terminal):

| Command | What it does |
|---|---|
| `sync-claude-chats.cmd` | Sync (asks before closing Claude) |
| `sync-claude-chats.cmd -DryRun` | Show what would change, change nothing, leave Claude open |
| `sync-claude-chats.cmd -Yes` | Sync without asking before closing Claude |

The first time, run it with `-DryRun` to see what it would do.

## Requirements

- Windows 10 or 11 with Windows PowerShell 5.1 (built in)
- The Claude desktop app, with Claude Code chats in at least two accounts

macOS and Linux are not supported.

## Restoring a backup

Backups are in `%USERPROFILE%\ClaudeChatSync\backups`. Each run makes two files with the same time stamp:

- `sessions_<time>.zip`: your chat lists
- `claude_desktop_config_<time>.json`: your app settings, including groups

To restore:

1. Quit Claude completely.
2. Open the Claude data folder, usually `%LOCALAPPDATA%\Claude-Data\claude_<id>` (older installs: `%APPDATA%\Claude`).
3. Replace the `claude-code-sessions` folder with the one in the zip, and `claude_desktop_config.json` with the backup copy (rename it back).
4. Start Claude.

## Limitations and risks

- **It relies on undocumented app files.** The chat list and group formats are internal to the Claude desktop app and can change in any update without notice. If that happens the tool may stop working or show an error. It always makes a backup first and never writes a settings file that isn't valid JSON.
- **Groups are matched by name.** Two groups with the same name in one account are treated as one.
- **Rename and delete tracking starts after the first run.** The tool remembers what each account's groups looked like after the last sync, in `%USERPROFILE%\ClaudeChatSync\state.json`, to spot renames and deletions.
- **It syncs one PC only.** It does not move chats between computers.
- **Check the terms that apply to you.** Make sure your use of more than one account follows Anthropic's terms and your organization's policies.

## License

[MIT](LICENSE)
