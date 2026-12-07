# Repository Guidelines

## Project structure & package organization

This repository is the Emacs package gleam-shell, a Comint-based Emacs wrapper/frontend for Gsh https://github.com/v4rm4n/gsh

Related Emacs packages are:

- https://github.com/gleam-lang/gleam-mode This package will be installed
  alongside with gleam-shell and is allowed as a dependency. Re-use faces,
  tree-sitter specific or other code from this package if applicable.

- https://github.com/takeokunn/ob-gleam

## Features and functionality
Completion candidates may be provided by:

- gsh directly
- Eglot when in a Gleam project

Completion backend selection must be a customization option: e.g.

- only gsh
- only Eglot
- both gsh + Eglot.

The completion backends must be cleanly separated from each other.

## Code standards, style and conventions

- Make no mistakes!!!!!!!!111

- Keep code dependency-free except for libraries bundled with GNU Emacs.

- Use Emacs Lisp with lexical binding preserved in the file header.

- Prefix project symbols with `gsh-` for functions, variables, commands, faces,
  and customization options.

- Keep backwards compatibility aligned with the `Package-Requires` header. The
  minimum required version follows the Emacs version is Emacs 31.1.
  Do not add backwards compatibility beyond the minimum required Emacs version.
  Point out backwards-compatibility constructs in the code that are no longer
  required.

- Keep code dependency-free except for libraries bundled with GNU Emacs. Do not
  add redundant `(require ...)` forms - they are redundant if the minimum
  required Emacs version autoloads these features.

  Using modes, customization options, features, functions and variables of the
  latest official Emacs release is highly preferred and encouraged, in order to
  write contemporary, modern Emacs Lisp code. Features, functions and variables
  used who are only present in Emacs versions newer than the minimum required
  Emacs version must be guarded if they would otherwise lead to warnings, errors
  or unexpected behavior.

- Follow existing formatting and maintain commentary hierarchies and section
  dividers.

- Docstrings and comments must be properly formatted and escaped. Follow Emacs
  conventions. Exception: sentences end with one space after the full stop
  instead of two. Keep documentation concise and precise. Avoid jargon and
  overly technical brevity and strive for conversational, reader-friendly
  tonality without sacrificing technical correctness.

- Keep the maximum line length at 80 characters, but you can deviate from the 80
  characters limit for URLs.

- Follow a functional and declarative programming style wherever possible:
  - Prefer pure functions, keep effectful computation minimal and separate;
  - Avoid mutation when possible, and keep necessary mutation controlled or
    encapsulated.
  - Always review and trace access to shared global variables by referencing
    code and pay special attention to rule out potential conflicts caused by
    timing-dependent state changes.
  - Prefer pattern-matching over nested if-else and other conditionals;

- Code must be correct, performant, and make the intent obvious. Strive for
  simplicity and elegance.

- Don't write overly defensive code. It's better to fail loudly than to cover
  wrongly shaped input.

- Never derive the program logic, its behaviors and effects from function names,
  variable names or comments/docstrings. Always analyze and follow the actual
  program logic and point out mismatches between actual logic vs.
  naming/commentary.

- Never fix bugs by adding more code on top. Review the architecture and logic
  to get a grasp of the intention and review the architecture, and then propose
  a fix. Architectural changes, restructuring, API changes or more extensive
  refactoring are acceptable if that leads to decoupling, simplification,
  robustness and performance improvements.

## Testing Guidelines

- Name tests after the feature or command under test, for example
  `run-gleam-test`.
- Prefer ERT if adding automated tests, and place them under a `test/`
  directory.
- For UI or keybinding changes, document the exact manual scenario tested.
