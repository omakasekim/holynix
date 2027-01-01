# Changelog

All notable changes to HolyNix (`holy_unix` and `holyc`) are documented in this file.

## [0.4.1] - 2027-01-02

### Fixed
- `make test` failed from 1 January 2027 on: the test of `cal` looked for the year 2026.
- Commands that left out part of what was asked and still reported success:
  - `tail -n +N` printed the last N lines instead of everything from line N on, `tail -c N` printed the last 10 lines, and `tail -n 0` printed one line.
  - `head`, `tail`, `wc`, `sort`, `nl`, `fold` and `du` used only the last (`nl`: the first) of several files. They now use all of them, and `wc` adds a total.
  - `tr -cd SET` ignored the `-c` and deleted the wrong characters, `-s` was unknown, and classes such as `[:lower:]` and octal escapes such as `\012` were read letter by letter.
  - `cal MONTH YEAR` printed the current month, and `date +FORMAT` the usual line.
  - `env NAME=VALUE command` printed the environment instead of running the command.
  - `uname -r`, `-n` and `-m` printed the system name, `history N` the whole history, and `du -h` and `df -h` plain numbers.
  - `nl` numbered empty lines, and `ls -a` left out `.` and `..`.
- `"$@"` joined a function's arguments into one word. It now gives each argument as a word of its own.
- `! command` was taken for a history search ("event not found"). It now negates the exit status, also in `if !` and `while !`.
- An `elif` part of 1,017 to 1,023 characters was refused as a syntax error ("missing 'fi'").
- `uniq`, `xxd`, `hexdump`, `uname`, `du` and `df` refuse options and arguments they have no use for instead of passing over them.
- The simulated `curl -i` answer carried a fixed date in October 2026.
- 27 more regression tests cover the above.

## [0.4.0] - 2026-12-24

### Added
- `holy_unix --disk FILE` keeps the file system and the command history between sessions. A damaged disk file is refused and left as it is.
- Shell: file name patterns, `~`, `read`, and loops, `if` and `case` in pipelines or with redirections (`while read l; do ...; done < file`). `cp -r`, `rm -r -f`, `mkdir -p`, regular expressions in `grep` and `sed`, more `test` operators, and a real `ls -l`.
- Ctrl+C stops the running command (status 130).
- HolyC interpreter: blocks over several lines and `&= |= ^= <<= >>=`; errors give exit status 1.
- `make sanitize`, 101 regression tests (part of `make test`, needs `python3`) and a fuzzer that also compares HolyNix with `/bin/sh` and interpreted HolyC with compiled HolyC.

### Changed
- `poke`, `peek` and `memdump` work on a simulated 1 MiB of RAM.
- `passwd`, `stty raw`, `sync` and `fork` say what they do not do instead of claiming success. `hcbench` measures; before, it printed invented numbers. `linecnt` no longer lists made-up line counts per subsystem.
- Files hold up to 64 MiB in total and pipes 16 MiB; words, lines and variables are no longer cut at fixed lengths.
- The README no longer calls HolyNix a microkernel, POSIX compliant or ring 0, and has a section on what it does not protect against.

### Fixed
- Crashes and memory errors from long words, paths and host names, bad descriptors and lengths, and damaged tar and RedSea images.
- Files removed while open, reused inodes, full disks and over-long names gave wrong data or silent loss; they now give an error.
- `chmod`, `chown`, reading and writing did not always check the owner, the permissions or the directories on the path.
- Compiled HolyC printed `I64` values above 32 bits wrongly with `%d`, and `tools/holyc` worked only from the project folder.
- Endless loops in the HolyC interpreter stop after 1,000,000 steps.

## [0.3.1] - 2026-12-22

### Fixed
- The 0.3.0 commit left the version in `uname`, `sysctl`, `man` pages and `/proc` at 0.2.0 while `--version` tests expected 0.3.0. Every version string now reads 0.3.1.

## [0.3.0] - 2026-12-22

### Added
- **Shell variables and expansion (`holysh`)**: `NAME=value` (alone, or before a command for that command only), `unset`, `${NAME}`, `${NAME:-word}`, `${#NAME}`, arithmetic expansion `$(( ))` (C precedence, 64-bit wrapping, short-circuit `&&`/`||`, division-by-zero error), and command substitution `$(command)` / `` `command` `` (nested up to 8 levels). `for` word lists are expanded, and `printenv NAME` prints one variable.

- **Functions and case**: `name() { ...; }` and `function name { ...; }` with `$1`-`$9`, `$#`, `$@`/`$*` and `return [N]` (recursion up to 64 deep); `case WORD in PATTERN|PATTERN) ...;; esac` with `*`, `?`, `[a-z]`, `[!x]` patterns. Both may span lines in scripts. `$(( ))` expands `$VAR`, `${...}` and `$(command)` inside the expression first.
- **Control flow**: `for`, `while` and `if` nest to any depth; `elif`, `until`, `break`, `continue` and `:` are added. Scripts (and `source`) may spread a block over several lines and put several `;`-separated commands on one line. A `while` loop runs up to 1,000,000 iterations, not 100, and says so when it stops; unclosed or empty blocks are syntax errors.
- **Standard error redirection**: `2>file`, `2>>file`, `2>/dev/null`, `2>&1` (errors join standard output, including into pipes), `&>file` and `>&2`. Redirections may appear anywhere in a command, and several may be combined.

### Security
- `tar -xf` wrote members outside the destination: an archive made with `cd /tmp/s/t; tar -cf a.tar ../x` and extracted into `/tmp/d/e` wrote `/tmp/d/x`. Members whose name has a `..` component are now skipped (reported, exit status 2), leading `/` is dropped, and `tar -cf` strips leading `/`, `./` and `../` from stored names like GNU tar.

### Fixed
- `tar -tf`/`-xf` accepted any data as a header: a file that is not a tar archive was listed or "extracted". The header checksum and size field are now checked, a truncated header block is an error, and member names are read within their fields (a 100-character name without a NUL ran into the following fields), with the ustar `prefix` joined in.
- Nested blocks ended at the first `done` or `fi`, so `for ... do for ... done; done` and an `if` inside an `if` failed.
- `2>&1` created a file named `&1` and swallowed the command's output; `2>file` passed `2` to the command as an argument and sent standard output to the file.
- A redirection to a file that cannot be opened is reported, and the command is not run.
- `|`, `<`, `>`, `;`, `&&`, `||` and `&` inside quotes or substitutions are no longer treated as operators (`echo 'x > y'` created a file named `y`).
- Exit status: built-ins that fail (`cat`, `ls`, `cp`, `mv`, `rm`, `mkdir`, `touch`, `kill`) now report it, so `&&`/`||` work after them. A pipeline's status is its last command's, and `holy_unix -c` exits with the last command's status.
- `mv` no longer deletes the source when copying to the destination fails.
- `for`/`while`/`if` bodies run every `;`-separated command (only the first one ran correctly before).
- `echo` and `export` no longer expand `$` a second time (`X='$HOME'; echo $X`), and `\$` gives a literal dollar sign.

## [0.2.0] - 2026-11-20

### Added
- **RedSea 64-Bit Contiguous Cluster Filesystem Engine (`src/holyc/RedSea.HC`)**:
  - Real contiguous cluster file reader (`redsea cat <image> <filename>`) reading sector payloads directly from disk images with bounds verification.
  - Contiguous cluster allocator and writer (`redsea put <image> <vfs_src> [redsea_name]`) managing Sector 1 cluster allocation bitmaps and Sector 2 root directory entries.
  - File extractor (`redsea extract <image> <filename> <dest_vfs_path>`) transferring RedSea cluster payloads into the VFS.
  - Volume consistency verifier (`redsea fsck [--json] <image>`) validating boot signatures (`0x88AA`), OEM identifiers, cluster bitmap allocation consistency, overlap detection, bounds checks, and 64-bit FNV-1a volume checksums.
  - Structured JSON output modes for `redsea inspect --json` and `redsea ls --json`.
- **Recursive-Descent HolyC Expression Parser, Control Flow & Ring-0 x86-64 Disassembler (`src/holyc/HolyC_Repl.HC`, `src/holyc/Shell.HC`)**:
  - Full operator-precedence recursive-descent expression parser supporting parentheses, unary operators (`-`, `+`, `~`, `!`), multiplicative (`*`, `/`, `%` with division-by-zero and `INT64_MIN` overflow protection), additive (`+`, `-`), bitwise shifts (`<<`, `>>`), relational/equality (`<`, `<=`, `>`, `>=`, `==`, `!=`), bitwise (`&`, `^`, `|`), logical (`&&`, `||`), hexadecimal (`0x...`) and binary (`0b...`) literals, macro values, and CPU register symbols (`RAX`..`RIP`).
  - Control flow execution (`if`/`else`, `while`, `for`), compound assignments (`+=`, `-=`, `*=`, `/=`, `%=`, `++`, `--`), and multi-argument formatted HolyC implicit print statements.
  - CLI inline HolyC evaluation (`./bin/holy_unix --eval "<code>"` / `-e` and `holyc -e "<code>"` in `holysh`).
  - Expanded Ring-0 inline assembly (`asm { ... }`) register arithmetic (`mov`, `add`, `sub`, `xor`, `and`, `or`, `imul`, `shl`, `shr`, `inc`, `dec`, `push`, `pop`, `syscall`, `int 0x80`, `ret`).
  - Arbitrary x86-64 machine byte sequence disassembler (`disasm [--json] --hex "<hex_bytes>"`) decoding REX.W prefixes, ModR/M register and displacement modes, immediates, relative calls/jumps, stack operations, and system calls.
- **HolyC Compiler & Transpiler AST Telemetry and Syntax Verification (`tools/holyc.c`)**:
  - Added `--ast` and `--json` flags to inspect HolyC translation units, reporting included files, line counts, transpiled byte counts, discovered `class` definitions, implicit print counts, bare function call counts, and inline assembly blocks.
  - Added `--check` flag for fast syntax and C11 type checking (`-fsyntax-only`) without linking.
  - Added lexical hardening to detect and reject unterminated block comments, unclosed `asm` blocks, and unterminated string literals.
- **Structured JSON Kernel Introspection, DolDoc Analysis & Benchmark Modes**:
  - Added `--version` (`-v`) and `--bench [--json]` flags to `holy_unix`.
  - Added `--json` output mode to `ps`, `lsmod`, `vmstat`, `uname`, `linecnt`, `hcbench`, and `disasm`.
  - Added `doldoc --strip <file.DD>` (plain-text extraction) and `doldoc --json <file.DD>` (structured tag, link, tree, color, and unclosed-tag analysis).
- **Automated Verification Suites**:
  - Expanded in-kernel self-tests (`./bin/holy_unix --test`) from 45 to 55 tests.
  - Expanded Linux/POSIX and HolyNix TDD compliance test suite (`./tests/test_linux_kernel`) from 14 suites (216 assertions) to 18 suites (270 assertions).

### Changed
- Aligned compiler, kernel, ProcFS, sysctl, manual page, and shell version constants to `0.2.0` (`0.2.0-holyc`).
- Updated GitHub Actions CI workflow (`.github/workflows/ci.yml`) to execute the C11/HolyC build and 55 in-kernel + 270 TDD verification suites across Ubuntu and macOS runners with SHA-pinned actions.
