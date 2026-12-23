# MyComputerAgent (mca)

A local-first desktop copilot for macOS, written in Swift. It observes the
screen, keeps a searchable history on the same machine, answers in chat, and can
operate other apps after asking for approval.

- What it does and how to run it: [README.md](README.md), [manual](docs/manual/MANUAL.md)
- Security and privacy boundaries: [SECURITY.md](SECURITY.md)
- Which file to read for which task: [docs/harness/project-map.md](docs/harness/project-map.md)
- Design decisions: [docs/architecture/](docs/architecture), [docs/features/](docs/features)
- Whether operating a real screen works: [docs/evals/](docs/evals)

Modules depend in one direction (`Package.swift`): Core → Sensing → Perception →
Memory → Reasoning → Realtime → Interop → Presentation.
