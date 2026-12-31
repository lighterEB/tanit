# Tanit Development Guidelines

## Project Scope

- Tanit is a native desktop agent workbench implemented independently in Zig.
- The initial target platforms are Windows and macOS. Use NanoUI for the interface.
- Study [Pi](https://github.com/earendil-works/pi) for harness design, [Graff](https://github.com/justrach/codegraff) for Zig engineering practices, and [NanoHarness](https://github.com/justrach/nanoharness) for desktop interactions. These projects are references, not templates for the repository layout.
- Draw on experience with Qingluan, but do not target migration or compatibility.
- Respect each project's license. Do not copy Graff code or code under incompatible licenses.

## Language

- Use English for repository documentation, code comments, commit messages, and pull requests.
- Provide English and Simplified Chinese desktop copy in `src/i18n/strings.zig`, including accessibility labels, prompts and user-facing errors. Follow the system UI language by default, falling back to English. Keep CLI messages in Simplified Chinese for now. Preserve user content, tool payloads, provider identifiers and machine-readable fields. Pin the fixture language when selecting controls by text.

## Desktop UI

- For Tanit interface design, implementation, or review, follow the [tanit-ui skill](.agents/skills/tanit-ui/SKILL.md) and the relevant sections of [the desktop design reference](docs/design.md). Treat prototype behavior as a design target, not evidence of native support.

## UI Copy

- Describe what users can do, what happened, and what to do next. Use concise, natural, precise language. Avoid redundant explanations and unnecessary guidance.
- Write for the finished product. Do not include internal discussions, thought processes, design rationale, trade-offs, or notes from developers or AI assistants.
- Leave out development milestones, temporary workarounds, refactoring plans, and TODOs. Describe current limitations in terms of their impact on users.
- Omit implementation details such as internal architecture, function names, variables, and data structures unless users need them to complete a task or resolve an error.
- These rules apply to interface copy, not to conversation content, code, commands, logs, or model parameters that users view or edit.

## Development Principles

- Meet real needs with simple, clear, maintainable code.
- Avoid overengineering, excessive defensive checks, and abstractions that serve no practical purpose.
- Prefer the Zig standard library and existing dependencies over reimplementing available functionality.
- Organize modules by responsibility. Avoid both monolithic files and unnecessary fragmentation.
- Fix root causes. Do not mask defects with temporary patches or silent fallbacks.

## Zig Development

- Load the `zig-0-17` skill before writing, reviewing, or refactoring Zig code.
- Target Zig 0.17.1. If the skill's 0.17.0 guidance conflicts with the pinned compiler or its bundled standard library, follow the 0.17.1 toolchain.
- Avoid APIs specific to older or unreleased Zig versions. Verify changes with the pinned toolchain.

## Architecture

- Keep the agent core independent of UI frameworks so it can be built and tested on its own.
- Keep network requests, model inference, and tool execution off the UI event loop.
- Make memory ownership, allocator choices, and resource lifetimes explicit. Use `defer` and `errdefer` where appropriate.
- Separate shared logic from genuinely platform-specific implementations.
- Use the toolchain and dependency versions pinned by the project.
- Reproduce and isolate NanoUI defects before proposing an upstream fix. Maintain a fork only if necessary.

## Testing and Acceptance

- Use tests to improve product quality and verify fixes. Test counts, coverage figures, and an all-green suite are not development goals.
- When fixing a defect, first reproduce the reported behavior and identify its root cause. Then apply the fix and verify the original scenario.
- Test observable behavior rather than implementation details. Avoid redundant tests for getters, simple pass-throughs, constants, and behavior already covered by the framework.
- Use mocks only when necessary. Mocked results do not establish that a real integration works.
- Keep routine desktop checks focused on user actions, persisted state and permission boundaries. Prefer shortcuts, accessibility actions and localized catalog keys over literal labels, placeholder spacing and coordinates. Keep layout-sensitive playback in `src/ui_playback.zig` for explicit review. See [UI checks](docs/development.md#ui-checks).
- Reuse and improve existing tests before adding new ones. Not every code change needs a new test.
- After making changes, run the applicable builds and tests and verify the affected behavior.
- Verify UI, input method, window management, and platform integration issues through hands-on interaction on the affected platforms. Screenshots and unit tests cannot replace these checks.
- Verify core capabilities such as model protocols, tool calls, and session recovery end to end using real integrations.
- Never change correct application logic, weaken assertions, hide errors, or add unnecessary fallbacks just to make tests pass.
- Consolidate or simplify redundant, brittle, or uninformative tests. Remove them only when there is a clear justification.
- Report automated tests, cross-compilation, and native verification on each platform separately. Distinguish verified, unverified, and failed checks. Never use passing tests to conceal known issues or mark unverified functionality as complete.

## Documentation and Version Control

- Keep the code, architecture documentation, and product behavior consistent.
- Update only documentation affected by the change. Avoid duplicating information.
- Do not commit or open a pull request until applicable local checks have finished with clear results.
- Group commits by complete feature or fix, or follow the user's requested cadence. Do not commit, push, or update a pull request after every edit.
- Keep secrets, local toolchains, dependency caches, and user data out of version control.
- Do not change version numbers, push, publish releases, or perform destructive Git operations without authorization.
