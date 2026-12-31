# EPR Register & Enrol

Umbrella repository for the EPR Register & Enrol services. The services and
their local auth stubs are tracked here as **git submodules** under `lib/`:

| Submodule | Purpose |
| --- | --- |
| [`lib/epr-register-enrol-frontend`](lib/epr-register-enrol-frontend) | Public-facing register & enrol frontend |
| [`lib/epr-register-enrol-backend`](lib/epr-register-enrol-backend) | Public-facing register & enrol backend |
| [`lib/epr-register-enrol-management-fe`](lib/epr-register-enrol-management-fe) | Internal case-management frontend |
| [`lib/epr-register-enrol-management-be`](lib/epr-register-enrol-management-be) | Internal case-management backend |
| [`lib/epr-register-enrol-admin`](lib/epr-register-enrol-admin) | Internal read-only Admin UI for production support |
| [`lib/epr-register-enrol-admin-tests`](lib/epr-register-enrol-admin-tests) | Admin UI smoke tests (WebdriverIO, `@smoketest`) |
| [`lib/epr-register-enrol-entra-stub`](lib/epr-register-enrol-entra-stub) | Azure Entra ID stub (case-management sign-in) |
| [`lib/epr-register-enrol-defra-id-stub`](lib/epr-register-enrol-defra-id-stub) | Defra ID stub (operator sign-in) |

## Cloning

Clone the repo together with all submodules in one go:

```bash
git clone --recurse-submodules git@github.com:DEFRA/epr-register-enrol.git
cd epr-register-enrol
```

If you have already cloned without `--recurse-submodules`, initialise them:

```bash
git submodule update --init --recursive
```

## Pulling the latest `main` for every submodule

To bring the umbrella repo and every submodule up to date with the latest
`main` from their respective remotes:

```bash
# 1. Update the umbrella repo
git pull --rebase

# 2. Fetch and check out the latest main in every submodule
git submodule foreach 'git fetch origin && git checkout main && git pull --ff-only origin main'

# 3. (Optional) sync the umbrella's pinned submodule SHAs to whatever you just pulled
git submodule update --remote --merge
```

If you only need to sync to the SHAs already pinned in this repo (i.e. you do
**not** want the bleeding edge of each submodule's `main`), run instead:

```bash
git submodule update --init --recursive
```

## Running locally

Set secrets as environment variables:

```bash
cp .env.example .env
```

Edit the .env file, adding secrets as required.

A root [`compose.yml`](compose.yml) brings up all four services plus their
shared dependencies (MongoDB, Redis, and the Floci AWS emulator) on a single
Docker network.

MongoDB runs as a single-node replica set (`rs0`), because both backends use
multi-document transactions (RA-739). Its healthcheck initiates the set on
first start, and an existing `mongodb-data` volume keeps its data. From the
host, connect with `directConnection=true`, because the set advertises its
member as `mongodb:27017`:

```bash
mongosh "mongodb://127.0.0.1:27017/?directConnection=true"
```

Start the full stack with hot-reload:

```bash
docker compose up --watch
```

With `--watch`:

- **Backend services** run `dotnet watch` inside the container; edits to `.cs`
  / `.json` files are synced and trigger an in-process rebuild. Edits to a
  `.csproj` or `.sln` rebuild the image.
- **Frontend services** run `nodemon` inside the container; edits under `src/`
  are synced and trigger a restart. Edits to `package*.json` or the bundler
  config rebuild the image.

Other useful commands:

```bash
docker compose up --build -d   # plain run (no hot-reload)
docker compose logs -f         # tail logs from all services
docker compose down -v         # stop and remove containers + volumes
```

### Service URLs

| Service | URL |
| --- | --- |
| Case-management frontend        | http://localhost:5001 |
| Case-management backend         | http://localhost:8085 |
| EPR Register & Enrol frontend   | http://localhost:3000 |
| EPR Register & Enrol backend    | http://localhost:8080 |
| Admin UI (sign in as `support.readonly@test.gov.uk`, password `pass`) | http://localhost:3001 |
| Entra ID stub (Admin UI sign-in) | http://localhost:3010 |
| Defra ID stub (`defra-id-stub` profile) | http://localhost:3200 |

(See each submodule's own `README.md` for ports and configuration specific to
that service.)

### Using the Admin UI

The stack runs the internal, read-only Admin UI
([`lib/epr-register-enrol-admin`](lib/epr-register-enrol-admin)) with its own
Entra ID stub. If the submodule folder is empty, fetch it first:

```bash
git submodule update --init lib/epr-register-enrol-admin
docker compose up --build -d epr-register-enrol-admin
```

Open http://localhost:3001 and sign in as `support.readonly@test.gov.uk` with
password `pass`. `no.role@test.gov.uk`, with the same password, shows what a
user without the role sees. The second command also starts the backends the
Admin UI reads from.

It signs its calls to the operator backend with a local-only secret
(`local-dev-secret` in `compose.yml`). Its calls to the case management backend
are unsigned, which that backend accepts in Development.

### Signing in with the Defra ID stub

The operator frontend's stub chooser can also offer **Sign in with Defra ID**,
which runs the frontend's real Defra ID login. Locally that can go to
[epr-register-enrol-defra-id-stub](https://github.com/DEFRA/epr-register-enrol-defra-id-stub)
instead of real Defra ID. It is behind the `defra-id-stub` compose profile, so
the default stack is unchanged. In `.env`, set:

```
COMPOSE_PROFILES: defra-id-stub
DEFRA_ID_CLIENT_ID: epr-register-enrol-frontend
DEFRA_ID_CLIENT_SECRET: operator-journey-stub-secret
DEFRA_ID_DISCOVERY_URL: http://epr-register-enrol-defra-id-stub:3000/.well-known/openid-configuration
```

Then `docker compose up`. The stub runs on http://localhost:3200 from the
`defradigital/epr-register-enrol-defra-id-stub` image (set
`EPR_REGISTER_ENROL_DEFRA_ID_STUB` to pick a tag). To run a local build, build
it from the stub repo with
`docker build --tag defradigital/epr-register-enrol-defra-id-stub:local .` and
set `EPR_REGISTER_ENROL_DEFRA_ID_STUB=local`.

Sign in as one of the stub's seed users, for example
`newdev.recycling@test.gov.uk`. Each has a Defra ID relationship to one of the
organisations 50001, 50002 or 50003, which the backend's stub Re-Ex links to
the Defra organisation with the same id, so that user can open that
organisation's accreditation pages. The stub's README lists the users and
explains how to register more.

### Paying for in-year changes (GOV.UK Pay)

Card payment for in-year ORS changes (RA-600) goes to GOV.UK Pay's sandbox.
Each agency has its own GOV.UK Pay service (RA-860), so put a **test** API key
for each service in the Non Prod GOV.UK Pay account in `.env`:
`GOV_PAY__EA__API_KEY` for England and `GOV_PAY__NRW__API_KEY` for Wales (see
[`.env.example`](.env.example)). Without an agency's key, its operators aren't
offered card payment and pay by bank transfer. GOV.UK Pay's test cards are in
its documentation (for example `4444333322221111` succeeds and
`4000000000000002` is declined).

The fe-tests `@monorepo` specs (`npm run test:monorepo`, run against this
stack) expect card to be offered before they choose bank transfer, so they need
both keys set too. Any value will do for them: they never pay by card.

[`scripts/payment-test-data.sh`](scripts/payment-test-data.sh) gives each
payment scenario its own dev org. 50030, 50031, 50033 to 50035 and 50038 to
50041 each get one submitted, unpaid in-year change application, to come back
and pay later. 50032's change is made but not submitted. 50036, 50037 and
50045 to 50049 are left with nothing raised, to add sites, submit and pay
straight through.

GOV.UK Pay takes cards for England (EA) and Wales (NRW) only, each into its
own agency's service (RA-860); Scotland (SEPA) and Northern Ireland (NIEA) pay
by bank transfer. 50030 to 50037 are English (EA):

| Org | Scenario |
| --- | --- |
| 50030 | 1 paid change, to pay by card |
| 50031 | 1 paid change, to pay by bank transfer (duly made in Case Management) |
| 50032 | 1 free change (an ORS update), made but not submitted: submit it and see there is no payment step |
| 50033 | 5 paid and 3 free changes, to pay by card |
| 50034 | 5 paid and 3 free changes, to pay by bank transfer |
| 50035 | 153 paid changes: £50,184, over the £50,000 card limit |
| 50036 | Nothing raised: 5 accredited and 5 registered ORSs, to pay by card |
| 50037 | Nothing raised: 5 accredited and 5 registered ORSs, to pay by bank transfer |
| 50038 | England (EA): 2 paid and 1 free change, by card (EA service) or bank transfer |
| 50039 | Wales (NRW): 2 paid and 1 free change, by card (NRW service) or bank transfer |
| 50040 | Scotland (SEPA): 2 paid and 1 free change, bank transfer only |
| 50041 | Northern Ireland (NIEA): 2 paid and 1 free change, bank transfer only |
| 50045, 50046 | England (EA), nothing raised: 5 accredited and 5 registered ORSs, to explore |
| 50047 | Wales (NRW), nothing raised: the same |
| 50048 | Scotland (SEPA), nothing raised: the same, bank transfer only |
| 50049 | Northern Ireland (NIEA), nothing raised: the same, bank transfer only |

```bash
scripts/payment-test-data.sh          # clear every scenario org and set up the submitted ones again
scripts/payment-test-data.sh reset    # clear only: fresh orgs, nothing submitted
scripts/payment-test-data.sh status   # each scenario's references, charge and payment state
```

It only touches those orgs, in both databases (operator and Case
Management), and restarts the operator backend so its dev seed recreates
them. The orgs come from the backend's dev seed, so they need a backend
built from RA-600 or later. Sign in as the stub operator and open
`http://localhost:3000/manage/<org>/R<yy>EX0<org>0001PL/Plastic`.

## Running the frontend E2E journey tests locally

The `epr-register-enrol-fe-tests` submodule carries its own Docker Compose
stack and a WebdriverIO suite. Running it the way described here mirrors CI:
Linux containers, the same Selenium Chrome image, and a real backend.

**The test runner must run inside a Linux container.** The suite's
`esm-module-alias` loader does not work on Windows, so running `npx wdio`
directly on a Windows host will fail regardless of how the stack is configured.

### 1. Free the ports

The root stack and the fe-tests stack both bind 3000, 8080 and 4444, so only
one can run at a time. Stop the root stack first:

```bash
docker compose down
```

If a previous fe-tests run left containers up and unhealthy, clear them:

```bash
cd lib/epr-register-enrol-fe-tests && docker compose down -v
```

### 2. Build the service images from local source

So the tests exercise your working copy rather than a published image:

```bash
docker build -t defradigital/epr-register-enrol-frontend:local lib/epr-register-enrol-frontend
docker build -t defradigital/epr-register-enrol-backend:local  --build-arg SKIP_TESTS=true lib/epr-register-enrol-backend
```

`SKIP_TESTS=true` skips the backend's unit tests in its image build (over 15
minutes), so run them yourself (`dotnet test` in the backend) on any backend
change. CI passes it only for e2e image builds, because the backend's unit
tests run once per PR, in the backend's own PR check (`Run Pull Request
Checks`), which must pass. The default build, and so publish, still runs them.

### 3. Start the test stack

From the fe-tests submodule. This brings up MongoDB, Redis, the Floci AWS
emulator, the CDP uploader, both services and Selenium Chrome:

```bash
cd lib/epr-register-enrol-fe-tests
EPR_REGISTER_ENROL_FRONTEND=local \
EPR_REGISTER_ENROL_BACKEND=local \
docker compose up --wait --wait-timeout 300 -d
```

Every container must reach `Up` or `(healthy)`. Check with `docker ps`, and on
a failure read that service's logs with `docker compose logs <service>`.

To test only frontend changes, skip the backend build and use the published
image: `EPR_REGISTER_ENROL_BACKEND=latest` (pull it first).

**A host port is already taken, or Docker runs on another machine.** The
runner reaches every service over the stack's own network, so the stack does
not need its host ports (3000, 3001, 4444, 7337, 8080). Start it with an
override that drops them. Keep the override outside the repo, for example
`~/fe-tests-no-ports.yml`:

```yaml
services:
  selenium-chrome:
    ports: !reset []
  cdp-uploader:
    ports: !reset []
  epr-register-enrol-frontend:
    ports: !reset []
  epr-register-enrol-frontend-query-disabled:
    ports: !reset []
  epr-register-enrol-backend:
    ports: !reset []
```

```bash
EPR_REGISTER_ENROL_FRONTEND=local \
EPR_REGISTER_ENROL_BACKEND=local \
docker compose -f compose.yml -f ~/fe-tests-no-ports.yml up --wait --wait-timeout 300 -d
```

### 4. Build the test runner image

```bash
docker build -t epr-fe-tests .
```

Skip this if the image exists and the suite hasn't changed since it was built
(`docker image inspect epr-fe-tests --format '{{.Created}}'`).

The image includes the docker CLI and its compose plugin. The `@docker-only`
specs need them: their MongoDB helpers reach the stack's database with
`docker compose exec`.

### 5. Run the suite

The runner needs:

- **The stack's network.** Compose names it after the project directory, so it
  is `epr-register-enrol-fe-tests_cdp-tenant`.
- **`docker/config/journey-tests.env`.** It holds the service clients the
  admin API specs sign as. `npm run test:github` loads it, but the container
  doesn't.
- **The Docker host and the compose project name.** The MongoDB helpers run
  `docker compose exec` from `/app`. `COMPOSE_PROJECT_NAME` points them at the
  stack, since the project name would otherwise be `app`.

From the fe-tests submodule, with Docker on this machine (Docker Desktop, or
Docker Engine on Linux), mount its socket. The runner then runs as root,
because the image's `node` user can't open the socket:

```bash
runner_args=(
  --network epr-register-enrol-fe-tests_cdp-tenant
  --entrypoint bash
  --env-file docker/config/journey-tests.env
  -e CHROMEDRIVER_URL=selenium-chrome
  -e BASE_URL=http://epr-register-enrol-frontend:3000
  -e API_BASE_URL=http://epr-register-enrol-backend:8080
  -e COMPOSE_PROJECT_NAME=epr-register-enrol-fe-tests
)
docker run --rm "${runner_args[@]}" \
  -v /var/run/docker.sock:/var/run/docker.sock -u root \
  epr-fe-tests -c "rm -rf allure-results allure-report && npx wdio run wdio.github.conf.js"
```

Then run the specs in `test/serial-specs` the same way, as CI does after the
parallel run: first the lanes, then the serial run. The lanes
(`wdio.github.lanes.conf.js`, `npm run test:github:lanes`) are the specs that
only share a seeded org with a parallel spec, so they run side by side once the
parallel run is over. The serial run (`wdio.github.serial.conf.js`, `npm run
test:github:serial`) takes the rest one at a time, because they change state
that every other spec shares:

```bash
docker run --rm "${runner_args[@]}" \
  -v /var/run/docker.sock:/var/run/docker.sock -u root \
  epr-fe-tests -c "npx wdio run wdio.github.lanes.conf.js"
docker run --rm "${runner_args[@]}" \
  -v /var/run/docker.sock:/var/run/docker.sock -u root \
  epr-fe-tests -c "npx wdio run wdio.github.serial.conf.js"
```

`E2E_SESSIONS` (default 4) sets how many browser sessions run at once, for both
the wdio workers and the Selenium container, as the CI action's `sessions`
input does. To change it, set it on `docker compose up` in step 3 and pass the
same value to the runner (`-e E2E_SESSIONS=<n>` in `runner_args`).

**Docker on another machine** (`DOCKER_HOST=tcp://…` with TLS). A bind mount
would be read from the Docker host's disk, not yours. So create the runner,
copy your client certificates into it, then start it. Replace the conf to
run the lanes and then the serial specs:

```bash
docker create --name epr-fe-runner "${runner_args[@]}" \
  -e DOCKER_HOST -e DOCKER_TLS_VERIFY=1 -e DOCKER_CERT_PATH=/tmp/docker-certs \
  epr-fe-tests -c "rm -rf allure-results allure-report && npx wdio run wdio.github.conf.js"
tar -C "${DOCKER_CERT_PATH:-$HOME/.docker}" --owner=1000 --group=1000 \
  --transform 's,^\.,docker-certs,' -cf - ./ca.pem ./cert.pem ./key.pem \
  | docker cp - epr-fe-runner:/tmp/
docker start -a epr-fe-runner; docker rm epr-fe-runner
```

Append `--spec test/specs/<name>.e2e.js` to the `wdio run` command to run a
single spec — for example `operator-accreditation` (the reprocessor journey),
`exporter-accreditation`, or `query-resubmit`.

Some specs take a seeded organisation's application through to a final state,
so a second run on the same stack can fail on them (`query-resubmit` does).
For a clean re-run, tear the stack down with `docker compose down -v` and
start it again.

### 6. Tear down

The stack is deliberately left running so you can re-run or debug. When
finished:

```bash
docker compose down -v          # from lib/epr-register-enrol-fe-tests
cd ../.. && docker compose up --wait -d   # restart the root dev stack
```

## Troubleshooting

- **Submodule directory is empty** — run
  `git submodule update --init --recursive`.
- **Submodule shows as "modified" in `git status`** — the checked-out SHA
  differs from the one pinned in this repo. Either commit the new SHA
  (`git add lib/<submodule> && git commit`) or reset it back with
  `git submodule update --init --recursive`.
- **`docker compose up --watch` doesn't pick up changes** — ensure
  `DOTNET_USE_POLLING_FILE_WATCHER=1` is set (already configured for backends)
  and that you are editing files inside the synced paths declared in
  `compose.yml`.
- **E2E tests fail immediately with a module-resolution error** — the suite is
  being run on the host rather than inside a container. The `esm-module-alias`
  loader only works on Linux; use the `docker run` invocation above.
- **E2E stack won't start, ports already allocated** — the root stack is still
  up. Run `docker compose down` at the repo root first; the two stacks both
  bind 3000, 8080 and 4444.
- **E2E tests can't reach the frontend** — the runner isn't on the stack's
  network. It must be started with
  `--network epr-register-enrol-fe-tests_cdp-tenant`, and `BASE_URL` must use
  the container name (`http://epr-register-enrol-frontend:3000`), not
  `localhost`.
