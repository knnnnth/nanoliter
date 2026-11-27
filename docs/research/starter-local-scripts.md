# What would local scripts provide without the extension host?

A script row would let you start a task you wrote, by name, from the launcher. The useful part is the trip it saves to Terminal: finding the right working directory, supplying an input, or retrieving the result. It does not require an extension API or Node host. The question for this manually installed Mac starter is whether you repeat a task that pays for that extra launcher behavior.

## Two workflows to measure

- **“Project status”** runs your own read-only executable for one fixed checkout. It returns the current branch and a short summary of changes. A searchable row and a copyable text result suffice; there is no form, browser or background refresh. If you always have that checkout open in Terminal, the row saves little.
- **“New meeting note”** asks for a meeting title, then runs your own executable to create a dated note from a local template and report its path. Now an input field, literal argument passing and a visible write failure matter. If the destination exists, the executable can refuse to overwrite it. A launcher confirmation can guard a deliberate write; it cannot enforce what the executable writes.

These are candidate workflows, not shipped commands or claims about the author's habits.

## What is actually separable? Evidence from the pinned Zig tree

| Layer | What the existing code does | What a host-free starter would still need |
| --- | --- | --- |
| Discovery and dispatch | The [scanner] reads headers in one data folder and one level below, adds `script:` targets to the ordinary index, and labels a folder row “Raycast.” [Dispatch] scans scripts regardless of Node and routes their rows to a separate runner. | A way to register a trusted path, name its row and select it. Neither the header format nor a directory scanner is essential. |
| Process | The [runner] starts a child from Zig with separate argument values, ignores stdin and defaults the working directory to the script's folder. On macOS it uses a fixed shell wrapper to merge stderr into stdout; the [command builder] selects the shebang interpreter or falls back to `/bin/sh`. This is not the same as executing a registered executable directly. | Define the executable, working directory, environment, and result. A script may choose an installed interpreter, even Node; that dependency belongs to that script, not to the launcher. No reason to install an interpreter for the user. |
| Interaction | The [runner] uses the same panel as extensions. It constructs form fields or a “Run?” detail with a Run action, receives field/action/pop events, and shows output with Copy and Run Again. Its [output lifecycle] watches a pipe, retains the first 256 KiB and kills the tracked child on stop. | A row alone buys invocation, not forms, confirmation, output or cancellation. Reuse only the interactions the workflow needs; retaining a compatible extension view/event model is a separate cost. |
| Build and runtime | The [app build] and [test build] import bundled `raycast/dist/host.js`; [extension code] embeds it, normally writes it to cache when Node is found, and invokes Node for extension/store commands. | Skipping extension rows or not installing Node is not a host-free build. The host import, embedding and runtime path belong to extensions, not local process execution. |

## Three scopes, not three compatible formats

**Omit scripts.** Keep running the tasks in Terminal. No executable registry, argument UI, child lifetime or output policy to maintain. Cost: no single launcher action for a repeated multi-step task. Merely opening an app or folder is weak evidence for a runner.

**Minimal native scripts.** A possible contract: explicitly register one author-controlled executable by path and label. Run only on deliberate selection; no scanning system folders or `PATH` for commands, downloads, community directories, third-party execution, timers or launch-on-index. Support no input for the first example, or one literal, non-secret text argument for the second. No shell command assembled from typed text. Show the path before approval; require renewed approval if the target is replaced or redirected. This buys the two workflows without a catalog or protocol, but makes registration, trust and failure handling the launcher's responsibility.

**Legacy format (contrast only; out of scope).** Raycast's [documented contract] requires schema version, title and mode, with optional confirmation and other metadata. Its [argument spec] defines up to three inputs, including masked passwords and dropdowns; its [output spec] and [toolkit enum] distinguish four modes. For example, Raycast's `inline` is a periodically refreshed first line in a row; the pinned Zig [runner] treats it as last-line output after explicit invocation. The runner also maps non-dropdown inputs to plain text. Reading old headers might save relabeling existing scripts, but callers would reasonably expect those semantics. Neither header parsing nor Raycast compatibility is proposed for this starter.

## Costs that remain even for one trusted command

- **Permissions.** Trust the executable and its interpreter, not its label. “Run?” is not isolation. [Apple documents] consent for protected folders and Automation; a Terminal run does not establish which prompt or denial this manually installed app and its child will see. Keep the actual operation narrow; report denial rather than requesting broad access by default.
- **Diagnostics and output.** Specify a working directory and interpreter lookup environment rather than assuming an interactive shell profile. Distinguish missing/non-executable file or missing interpreter, launch failure, nonzero exit, cancellation and successful empty output. For a short task, bounded, copyable plain text plus status suffices; label any truncation and avoid logging arguments or output by default. The [existing output lifecycle][output lifecycle] silently drops bytes beyond its cap; a retained “last line” then need not be the real last line.
- **Cancellation.** Decide what leaving the panel means and expose Stop while the child runs. The [existing stop path][output lifecycle] targets the tracked child, not an explicit process group; it provides no evidence that descendants stop or prior writes roll back. Do not promise either. A command that must survive dismissal, prompts for stdin, or spawns long-lived jobs has outgrown the examples above.

**Question for the author:** Name one command you wrote and ran repeatedly recently. What steps from invocation to usable result would a row eliminate, and would it still help with no arguments, no live dashboard and only a short text result? Actual frequency, the required permissions on the intended Mac, and whether the task needs to survive cancellation are unknown. Those answers distinguish the value of a simple row from the cost of a new command interface.

[scanner]: https://github.com/knnnnth/nanoliter/blob/9ce75f622392cfadc2d0a0486bc8b14949fea915/src/script_commands.zig#L56-L135
[command builder]: https://github.com/knnnnth/nanoliter/blob/9ce75f622392cfadc2d0a0486bc8b14949fea915/src/script_commands.zig#L137-L182
[dispatch]: https://github.com/knnnnth/nanoliter/blob/9ce75f622392cfadc2d0a0486bc8b14949fea915/src/raycast_live.zig#L12-L139
[runner]: https://github.com/knnnnth/nanoliter/blob/9ce75f622392cfadc2d0a0486bc8b14949fea915/src/script_run.zig#L63-L181
[output lifecycle]: https://github.com/knnnnth/nanoliter/blob/9ce75f622392cfadc2d0a0486bc8b14949fea915/src/script_run.zig#L181-L272
[app build]: https://github.com/knnnnth/nanoliter/blob/9ce75f622392cfadc2d0a0486bc8b14949fea915/build.zig#L26-L35
[test build]: https://github.com/knnnnth/nanoliter/blob/9ce75f622392cfadc2d0a0486bc8b14949fea915/build.zig#L73-L79
[extension code]: https://github.com/knnnnth/nanoliter/blob/9ce75f622392cfadc2d0a0486bc8b14949fea915/src/raycast.zig#L143-L203
[documented contract]: https://github.com/raycast/script-commands/blob/22947a6dda1d4fb0c502fb339d5ec41420533ef0/README.md#metadata
[argument spec]: https://github.com/raycast/script-commands/blob/22947a6dda1d4fb0c502fb339d5ec41420533ef0/documentation/ARGUMENTS.md
[output spec]: https://github.com/raycast/script-commands/blob/22947a6dda1d4fb0c502fb339d5ec41420533ef0/documentation/OUTPUTMODES.md
[toolkit enum]: https://github.com/raycast/script-commands/blob/22947a6dda1d4fb0c502fb339d5ec41420533ef0/Tools/Toolkit/Sources/ToolkitLibrary/Models/ScriptCommand%2BMode.swift
[Apple documents]: https://support.apple.com/guide/security/controlling-app-access-to-files-secddd1d86a6/web
