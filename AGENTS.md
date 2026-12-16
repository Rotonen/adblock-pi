# Guidance

- "It is not done when there is nothing more to add, it is done when there is nothing more to remove."
- Keep code and documentation clear to a new reader.
- Group related configuration settings by context before alphabetizing; preserve order where behavior depends on it.
- Give each linter its own workflow and pull request, using the project's locked dependencies.
- Try `ubuntu-slim` for GitHub Actions; if unsuitable, use the latest available explicitly versioned Ubuntu runner.
- Cancel superseded GitHub Actions runs for the same pull request without cancelling runs on `main`.
- Set explicit least-privilege workflow permissions.
- Use the latest stable actions, pinned to full commit SHAs with release versions in comments.
- Run the checks in the README's Development section.
- Use a pull request for each self-contained change; pull requests are squash-merged.
- Sign commits and keep them atomic; avoid WIP and snapshot commits.
- Rebase pull request branches as needed to keep their history clean.
