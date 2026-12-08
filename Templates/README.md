# Templates

Starting ignore files for a new project, split into documented sections. Rules
that could also match needed files are commented out, and the last section holds
the rules of the project itself.

## default.gitignore

Secrets, operating systems, editors, languages and infrastructure.

```bash
cp Templates/default.gitignore path/to/repo/.gitignore
```

## default.dockerignore

Keeps secrets, dependencies, caches and repository files out of the build
context. It goes at the root of the context, one per context.

```bash
cp Templates/default.dockerignore path/to/context/.dockerignore
```

Section 0 turns it into an allowlist: only the paths the Dockerfile copies are
sent.
