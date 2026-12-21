# CI_CD — Inception

How the Inception stack is checked, built, scanned and deployed automatically
with GitLab CI/CD, and why it is built this way.

The pipeline was added after the mandatory part of the project. It automates
what `make` already does; it does not replace it. The project still builds and
runs with a plain `make` and no CI at all — see DEV_DOC.md.

- Origin repository and pipelines: https://gitlab.com/AmandaFonteles/inception
- Public mirror: https://github.com/AmandaFonteles/inception (a GitLab push
  mirror: never push to it directly)

The pipeline pages, job logs and container registry are visible to project
members only (see [Security of a public project](#5-security-of-a-public-project)),
so the screenshots below are the public view of them.

## 1. Overview

```
lint ──▶ build ──▶ test ──▶ deploy ──▶ verify
│         │         │        └─────────┴── main only, on the VM's own runner
└─────────┴─────────┴── every branch, on GitLab-hosted runners
```

![A green pipeline on main, all five stages](docs/images/pipeline-main-green.png)

Two kinds of runner do the work:

| Runner | Where it runs | Executor | Used for | Why |
|---|---|---|---|---|
| GitLab-hosted (instance) runners | A fresh VM at GitLab for each job, thrown away afterwards | Docker | `lint`, `build`, `test` | These jobs run third-party tool images (hadolint, ShellCheck, scanners). A disposable machine is the right place for code I did not write. |
| `inception-vm` (project runner) | My ParrotOS VM, where the site lives | Shell | `deploy`, `verify` | A hosted runner cannot reach my VM. Deploying means running `make` on the host itself. |

## 2. The pipeline, job by job

Everything below is defined in `.gitlab-ci.yml`.

### lint — is the code acceptable?

| Job | Image | What it checks |
|---|---|---|
| `lint:dockerfiles` | `hadolint/hadolint:v2.15.1-debian` | Dockerfile best practices on the three Dockerfiles. `.hadolint.yml` ignores one rule (DL3008, pinning apt package versions) and says why. |
| `lint:shellscript` | `koalaman/shellcheck-alpine:v0.11.0` | ShellCheck on every entrypoint and every check script. |
| `lint:compose` | `docker:29.10.1-cli` | `docker compose config --quiet`: the Compose file is valid. `--quiet` so no resolved value is ever printed in the log. |
| `lint:subject` | `alpine:3.22` | The subject's rules as code: `secrets/` is not committed, and `srcs/requirements/tools/check_subject.sh` finds no `latest` tag, no untagged image, no `network: host`, no `links:`, no `tail -f` / `sleep infinity` / `while true`, and no base image other than `debian:<tag>` or `alpine:<tag>`. |

### build — do the images build?

`build` runs `make build` inside Docker-in-Docker (`docker:29.10.1-cli` with
the `docker:29.10.1-dind` service), so CI uses the same Makefile target as a
human. It then pushes the three images to the project's container registry,
tagged with the commit (`$CI_REGISTRY_IMAGE/<service>:$CI_COMMIT_SHORT_SHA`),
so the next stage scans and tests exactly what was built. It logs in with
`--password-stdin` so the registry token never appears on a command line.

`needs:` lists the four lint jobs: `build` starts as soon as they pass.

### test — are the images safe and correct?

| Job | What it does |
|---|---|
| `secret_detection` | GitLab Secret Detection (from the `Jobs/Secret-Detection.gitlab-ci.yml` template) scans the repository for committed credentials. Its report is kept one week, visible to project members with the Developer role or above. |
| `secret_detection:checker` | Reads that report with `jq` and **fails the pipeline on any finding**. It prints the rule, file and line — never the secret itself. |
| `container_scanning` ×3 | GitLab Container Scanning (Trivy) on each image, one job per service with `parallel:matrix`. It produces a vulnerability report per image; it does not fail the pipeline. |
| `test:nginx` | Starts the NGINX image alone (Docker-in-Docker) and runs `srcs/requirements/tools/test_nginx.sh`: PID 1 is nginx, it listens on 443 and nothing else, TLS 1.3 and 1.2 are accepted, TLS 1.1 and 1.0 are refused. The client runs at `SECLEVEL=0`, so a refusal can only come from the server. |

MariaDB and WordPress are not tested alone: they need their secrets and each
other. They are checked on the live stack, in `verify`.

### deploy — put `main` on the VM

Runs only on `main`, only on the `inception-vm` runner. See
[Deployment](#3-deployment).

### verify — does the live site work?

`verify:smoke` runs `srcs/requirements/tools/smoke_test.sh` on the VM right
after `deploy`:

- `https://afontele.42.fr` returns a WordPress page, and the certificate
  checks out against the one NGINX serves (retries for up to about a minute
  while WordPress waits for MariaDB);
- ports 80, 3306 and 9000 are closed from the host;
- PID 1 is `nginx`, `mysqld` and `php-fpm8.2` in the three containers.

It receives no secret: it has no `environment:` (see [Secrets](#4-secrets-three-layers)).

The same script works after a plain `make`, without CI:

```
$ sh srcs/requirements/tools/smoke_test.sh
ok:   https://afontele.42.fr serves WordPress with a matching certificate
ok:   port 80 is closed
ok:   port 3306 is closed
ok:   port 9000 is closed
ok:   nginx: PID 1 is nginx
ok:   mariadb: PID 1 is mysqld
ok:   wordpress: PID 1 is php-fpm8.2
```

### The checks really fail

Each check was tested on a branch that breaks it on purpose (for example a
`debian:latest` base image, or TLS 1.1 enabled in `nginx.conf`). The pipeline
went red, as it should, and `main` was never touched.

![A pipeline stopped by a deliberately broken branch](docs/images/pipeline-red-check.png)

## 3. Deployment

```yaml
# excerpt of .gitlab-ci.yml
deploy:
  stage: deploy
  tags: [inception-vm]                              # only my VM's runner
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH   # main only
  environment:
    name: production
    url: https://afontele.42.fr
  resource_group: production                        # one deploy at a time
  dependencies: []                                  # no artifacts in the deploy dir
```

What the script does, in order:

1. `rsync -a --delete` the checked-out commit into **`/srv/inception`**,
   leaving out `.git/`, `secrets/` and `srcs/.env`.
2. Writes the four passwords from CI/CD variables into
   `/srv/inception/secrets/` (directory `700`, files `600`).
3. `make -C /srv/inception` — the same `make` as a human would type.

**Why a fixed directory and not the runner's checkout?** The runner cleans its
working copy before each job (`git clean -ffdx`), which would delete the
untracked `secrets/` folder. `/srv/inception` (owner `gitlab-runner`, mode
`750`) belongs to the deploy alone. `rsync --delete` never removes excluded
paths, so the secrets and the VM's own `srcs/.env` survive every deploy.

**Why `resource_group`?** Two pushes close together would otherwise start
two deploys at the same time on the same stack.

The `production` environment records every deployment with its commit, and
links to the site.

![The production environment and its deployments](docs/images/environment-production.png)

**After a VM reboot**, Docker restarts the containers itself
(`restart: unless-stopped`). It ignores `depends_on` at that point; the site
comes back because the WordPress entrypoint retries the database connection
until MariaDB answers. This was tested with a real reboot.

**Rolling back**: in **Operate › Environments › production**, *Re-deploy* an
earlier deployment re-runs that commit's `deploy` job. (Not tested yet.)

## 4. Secrets: three layers

The four passwords are **File**-type CI/CD variables. GitLab writes each one
to a temporary file and puts the file's path in the variable, which is why
the deploy uses `install -m 600 "$DB_PASSWORD" …`.

| Variable | Becomes |
|---|---|
| `DB_ROOT_PASSWORD` | `secrets/db_root_password.txt` |
| `DB_PASSWORD` | `secrets/db_password.txt` |
| `WP_ADM_PASSWORD` | `secrets/wp_adm_password.txt` |
| `WP_USER_PASSWORD` | `secrets/wp_user_password.txt` |

Each one is:

- **Protected** — only pipelines on protected branches (`main`) get it;
- **Masked** — replaced by `[MASKED]` if it ever appears in a job log;
- **scoped to the `production` environment** — only jobs that declare
  `environment: production` get it, which means only `deploy`;
- **not expanded** — a `$` inside a value stays a `$`.

Protected alone is not enough: every job on `main` would receive the
passwords, including the hosted jobs that run third-party images. The
environment scope narrows it to one job, on my own runner. Protected branch +
protected runner + environment scope = three layers.

The values were generated with `openssl rand -hex 24` and are also kept in a
password manager. `CI_DEBUG_TRACE` is never enabled in this project: it prints
every variable.

MariaDB and WordPress create their users **once**, the first time they start,
from these values. Changing a value afterwards needs a fresh setup — see
USER_DOC.md, "Changing a password".

![The four File variables: protected, masked, scoped to production](docs/images/cicd-variables.png)

## 5. Security of a public project

The project is public because it is part of my portfolio. Anyone can read the
code and propose changes, so nothing in a branch may reach the VM:

- **The VM runner is protected** and does not pick up untagged jobs. Only jobs
  on protected branches, with the `inception-vm` tag, run on it. This matters:
  `gitlab-runner` is in the `docker` group, which is equivalent to root on the
  VM.
- **`main` is protected**: only I can push or merge to it.
- **Checks run on hosted runners**, with every tool image pinned to a version.
- **Registry and CI/CD pages are members-only.** The NGINX image contains the
  TLS private key generated at build time, and job logs are not meant for
  the public.
- **Secret Detection** fails the pipeline on any committed credential. A scan
  of the whole history found none.
- **The GitHub mirror** uses a fine-grained GitHub token limited to this one
  repository, with *Contents: read and write* only.

![The protected inception-vm runner](docs/images/runner-protected.png)

## 6. Setting it up from scratch

On GitLab (**Settings** of the project):

1. **Repository › Protected branches**: protect `main`.
2. **Repository › Mirroring repositories**: push mirror to the GitHub
   repository, authenticated with a fine-grained GitHub token (this
   repository only, *Contents: read and write*).
3. **General › Visibility**: CI/CD and Container registry visible to
   *Only project members*.
4. **CI/CD › Runners**: keep instance runners enabled, then create a project
   runner with the tag `inception-vm`, *Run untagged jobs* off, *Protected*
   on. Copy its token for the next step.
5. **CI/CD › Variables**: the four variables of [section 4](#4-secrets-three-layers),
   type *File*, *Protected*, *Masked*, *Expand variable reference* off,
   environment scope `production`.

On the VM (it must already run the project with `make`, see DEV_DOC.md):

```bash
# GitLab Runner from GitLab's official apt repository (see References), then:
sudo gitlab-runner register            # paste the token, executor: shell
sudo usermod -aG docker gitlab-runner  # lets the runner use Docker (root-equivalent)

# The deploy directory, owned by the runner
sudo install -d -o gitlab-runner -g gitlab-runner -m 750 /srv/inception
sudo -u gitlab-runner mkdir -p /srv/inception/srcs
sudo install -o gitlab-runner -g gitlab-runner -m 600 srcs/.env /srv/inception/srcs/.env

# The data directory, writable by the runner and by me (setgid: new
# folders inherit the docker group)
sudo install -d -o gitlab-runner -g docker -m 2775 /home/afontele/data
```

Then push to `main`.

**Check it worked:** all five stages are green, `verify:smoke` prints seven
`ok`, and `sudo gitlab-runner verify` reports the runner as alive.

## 7. Everyday use

| I want to… | How |
|---|---|
| Try a change | Push a branch: lint, build and test run; nothing is deployed. |
| Deploy | Merge to `main`. |
| Deploy again without a new commit | **Retry** on the `deploy` job, then on `verify:smoke`. |
| Look at the live stack | `sudo -u gitlab-runner make -C /srv/inception ps` (or `logs`) |
| Check the runner | `sudo gitlab-runner status` and `sudo gitlab-runner verify` |
| Run the checks without CI | `sh srcs/requirements/tools/check_subject.sh` · `sh srcs/requirements/tools/test_nginx.sh nginx:1.0` · `sh srcs/requirements/tools/smoke_test.sh` |
| Run the stack by hand from my own clone | First `sudo -u gitlab-runner make -C /srv/inception down`: fixed container names, port 443 and the data paths allow one stack per host. Give it back to CI afterwards with `make down` and a **Retry** on `deploy`. |
| Switch the VM off | Shut it down from inside (`sudo poweroff`), never with VirtualBox's *Power off* — see [Lessons](#10-problems-met-and-what-they-taught-me). |

## 8. Design decisions

- **GitLab CI rather than GitHub Actions.** GitLab appeared more often in the
  internship offers I looked at, so I chose the tool I am most likely to use
  at work. The repository lives on GitLab and is mirrored to GitHub, where my
  profile is.
- **A public project with protections** rather than a private one, because it
  is a portfolio piece.
- **Shell executor on the VM.** Deploying means running `make` and
  `docker compose` on the host; a Docker executor would need extra access to
  the host's Docker anyway.
- **Hosted runners for everything that does not need the VM.** Untrusted
  tool images never run on the machine that holds the secrets.
- **Passwords in File variables scoped to `production`** rather than kept
  only on the VM: the VM can be rebuilt from GitLab alone, and only one job
  ever receives them.
- **Build in CI and push by commit SHA**, so scans and tests run on the exact
  images built from that commit.
- **`srcs/.env` stays in the repository**: it holds no secret (domain,
  database name, usernames, emails), and the subject's own example layout
  includes it.

## 9. Known limitations and next steps

- **The VM rebuilds the images** instead of pulling the scanned ones from the
  registry, so what runs is not byte-for-byte what was scanned (apt package
  versions can move, and each build makes a new TLS key). Next step: build
  once, deploy the same images.
- **The TLS private key is baked into the NGINX image.** Better: generate it
  when the container starts, or pass it as a Docker secret.
- **During first-time setup, the WordPress entrypoint passes passwords as
  command-line arguments** to WP-CLI, so they are briefly visible in `ps`.
  Better: WP-CLI's `--prompt`, which reads them from standard input.
- **Tool images are pinned by tag, not by digest**, and the Container
  Scanning analyzer follows the template's version.
- **Most Container Scanning findings come from the Debian base image** and
  have no fixed version in bookworm yet.
- **The VM keeps its own copy of `srcs/.env`** (excluded from the deploy), so
  a change to `srcs/.env` on `main` does not reach it. Since the file is now
  in the repository, the exclusion can go.
- **One stack per host**: fixed container names, port 443 and absolute data
  paths. This is why full-stack checks run on the VM after the deploy, not in
  CI.
- **Rollback through *Re-deploy* is not tested yet.**

## 10. Problems met and what they taught me

| What happened | Cause | What I changed / learned |
|---|---|---|
| A secret audit before going public found passwords in an early commit, later deleted. | Deleting a file does not remove it from git history. | Changed every password, started a fresh history, ignored `secrets/`, added Secret Detection. |
| `docker` on the fresh Parrot VM was not Docker. | The distribution shipped a Podman wrapper under that name. | Installed Docker Engine from Docker's own repository. |
| The first pipeline failed with no job at all. | GitLab.com asks new accounts to verify their identity before using hosted runners. | Ran the first jobs on my own runner; verified the account later. |
| `make re` failed with "no space left on device". | The security tools preinstalled on the VM took most of the 32 GB disk. | Pruned Docker's build cache and removed the unused tool packages (after a dry run). |
| `check_subject.sh` could pass while broken. | `grep` exits 2 on an error, and the script treated it like 1 ("no match"). | A `case` on the exit code: 0 = violation, 1 = fine, anything else = the check itself failed. |
| The first Secret Detection report covered a single commit. | A normal pipeline scans the new commits, not the whole history. | Ran a historic scan once (whole history, no finding). |
| `build` failed on its first run. | Typos: `CI_REGITRY_USER`, and `$S` instead of `$s`. | Read the raw job log before guessing. |
| My first plan for the passwords was "Protected" alone. | Protected limits *branches*, not *jobs*: every job on `main`, including the third-party tool images, would have received them. | Environment scope `production`, so only `deploy` gets them. |
| `make fclean` by hand failed on `mkdir`. | `/home/afontele/data` belonged to the runner. | Group `docker` with the setgid bit (mode `2775`). |
| ShellCheck flagged SC2329 on functions that are used. | They are only called through `check "…" function`, which ShellCheck cannot follow. | A commented `disable` directive on each one. |
| `verify:smoke` passed with almost no margin. | WordPress needed ~32 s after the deploy; the retry budget was 30 s. | 20 retries instead of 10. |
| A hand-run stack answered **502 Bad Gateway**. | New passwords in `secrets/` against a database already set up with others: WordPress could not connect, so php-fpm never started. | The data and the secrets must match; MariaDB and WordPress create their users only once. |
| MariaDB stuck in a restart loop (`pread("ib_logfile0") … operating system error 5`). | The VM had been switched off with VirtualBox's *Power off*. VirtualBox ignores the guest's flush requests by default, so the last writes to MariaDB's redo log never fully reached the disk, and btrfs refused to return blocks whose checksum no longer matched. `dd` reproduced the error without Docker; `btrfs scrub` showed only MariaDB's log files were damaged. | Recreated the database (`make fclean && make`, same passwords). The VM is now always shut down from inside. |

## References

- `.gitlab-ci.yml` keyword reference — https://docs.gitlab.com/ci/yaml/
- CI/CD variables — https://docs.gitlab.com/ci/variables/
- Environments — https://docs.gitlab.com/ci/environments/
- Resource groups — https://docs.gitlab.com/ci/resource_groups/
- Docker-in-Docker builds — https://docs.gitlab.com/ci/docker/using_docker_build/
- GitLab-hosted Linux runners — https://docs.gitlab.com/ci/runners/hosted_runners/linux/
- Install GitLab Runner from GitLab's repository — https://docs.gitlab.com/runner/install/linux-repository/
- Shell executor — https://docs.gitlab.com/runner/executors/shell/
- Secret Detection — https://docs.gitlab.com/user/application_security/secret_detection/
- Container Scanning — https://docs.gitlab.com/user/application_security/container_scanning/
- Push mirroring — https://docs.gitlab.com/user/project/repository/mirror/push/
- hadolint — https://github.com/hadolint/hadolint
- ShellCheck — https://www.shellcheck.net/
