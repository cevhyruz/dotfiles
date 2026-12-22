# Repository Structure

    dotfiles/
    ├── config/          ← app and tool configs, linked into ~/.config
    ├── docs/            ← documentation
    ├── etc/             ← system-wide config, copied (not linked) into /etc
    ├── home/            ← files that must live directly in $HOME, linked there
    ├── local/           ← user-level files, linked into ~/.local
    ├── scripts/         ← dotfiles management scripts
    ├── test/            ← the test suite
    └── bootstrap.sh     ← entry point for setting up the dotfiles

- **`scripts/`** - For installing fonts, creating symlinks, creating directories,
  enabling/disabling a dotfiles feature.

- **`local/bin`** - Custom executables/scripts that doesn't exactly fit the
  category of an app nor config. This directory will be appended to `$PATH`.

  for example, a file browser script that depends on multiple tools
  like `fzf`, `less`, `vim`/`nvim`, `git`, `batcat`, `ag`, `rg`, `fdfind` etc..
  this will now have a new name depending on it's purpose. for example as `lsf`.
  which means "list files"

  Note!: The `dotfiles` dispatcher command will also be here as it needed to be on `$PATH`
