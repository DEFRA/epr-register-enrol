#!/usr/bin/env bash
# RA-600: reset the GOV.UK Pay manual test data on the local stack, then submit
# one unpaid in-year change application per scenario, ready to pay.
#
#   scripts/payment-test-data.sh          reset, then set up A to L (the default)
#   scripts/payment-test-data.sh reset    clear only: the orgs come back fresh, nothing submitted
#   scripts/payment-test-data.sh status   show where each scenario's payment stands
#
# Each scenario has its own dev org (backend DevExporterOrg.PaymentScenarios):
#   50030 A  1 paid change, to pay by card
#   50031 B  1 paid change, to pay by bank transfer (duly made in Case Management)
#   50032 C  1 free change (an ORS update), ready but not submitted: submit it and see there's no payment step
#   50033 D  5 paid and 3 free changes, to pay by card
#   50034 E  5 paid and 3 free changes, to pay by bank transfer
#   50035 F  153 paid changes: £50,184, over the £50,000 card limit
#   50036 G  nothing raised: 5 accredited and 5 registered ORSs, to pay by card
#   50037 H  nothing raised: 5 accredited and 5 registered ORSs, to pay by bank transfer
#   50038 I  England (EA): 2 paid and 1 free change, card or bank transfer
#   50039 J  Wales (NRW): 2 paid and 1 free change, card or bank transfer
#   50040 K  Scotland (SEPA): 2 paid and 1 free change, bank transfer only
#   50041 L  Northern Ireland (NIEA): 2 paid and 1 free change, bank transfer only
#   50045 M  England (EA): nothing raised, 5 accredited and 5 registered ORSs, for exploratory testing
#   50046 N  England (EA): the same
#   50047 O  Wales (NRW): the same
#   50048 P  Scotland (SEPA): the same, bank transfer only
#   50049 Q  Northern Ireland (NIEA): the same, bank transfer only
#
# A, B, D to F and I to L get one submitted, unpaid application each, to pay
# later; I to L check each regulator's routing, bank details and payment
# reference (GOV.UK Pay takes cards for the EA and NRW only, each in its own
# agency's GOV.UK Pay service, RA-860). C
# gets its change made but not submitted. G, H and M to Q are left with nothing raised,
# to add sites, submit and pay straight through.
#
# Reset deletes only these orgs' data, in both databases: change requests,
# payments, accreditation, registration and their domain-model versions in the
# operator backend's; work items and submissions in Case Management's. Then the
# backend restarts and its dev seed puts the orgs back as new.
#
# The year is the seed's, read from the backend (the year its clock said when
# it started, which is not this machine's if the stack started before
# 1 January). Set YEAR to use another.
set -euo pipefail

cd "$(dirname "$0")/.."

BACKEND=${BACKEND:-http://localhost:8080}
FRONTEND=${FRONTEND:-http://localhost:3000}
MONGO_CONTAINER=${MONGO_CONTAINER:-epr-register-enrol-mongodb-1}
BACKEND_SERVICE=epr-register-enrol-backend
YEAR_OVERRIDE=${YEAR:-}
YEAR=""
YY=""
ORGS=(50030 50031 50032 50033 50034 50035 50036 50037 50038 50039 50040 50041 50045 50046 50047 50048 50049)

OUT=$(mktemp "${TMPDIR:-/tmp}/payment-test-data.XXXXXX")
trap 'rm -f "$OUT"' EXIT

app_id() { printf 'a%s%019d' "$YEAR" "$1"; }

# The regulator's letter in an org's registration number, and the payment
# reference the frontend gives its nation (paymentDetails.js).
agency_for() {
  case $1 in
    50039 | 50047) echo W ;; 50040 | 50048) echo S ;; 50041 | 50049) echo N ;; *) echo E ;;
  esac
}
payment_reference_for() {
  case $(agency_for "$1") in
    W) echo "PREX/$1" ;; S) echo "E800 81581/$1" ;; N) echo "NI/PR/REEX/$1" ;; *) echo "PR/PK/EXP/$1" ;;
  esac
}

# The year of the first scenario org's seeded accreditation (its newest Plastic
# exporter one), or nothing if the backend has none yet.
seeded_year() {
  curl -sf "$BACKEND/api/v1/accreditation-applications/${ORGS[0]}" | python3 -c '
import json, sys
years = [a["year"] for a in json.load(sys.stdin) if a.get("isExporter") and a.get("materialType") == "Plastic"]
print(max(years) if years else "")' 2>/dev/null || true
}

# Sets YEAR, and YY and app_id with it: YEAR if given, else the seed's. With
# "wait", polls while the backend restarts and reseeds.
use_year() {
  local tries=1
  [[ ${1:-} == wait ]] && tries=30
  YEAR=$YEAR_OVERRIDE
  while [[ -z $YEAR ]]; do
    YEAR=$(seeded_year)
    [[ -n $YEAR ]] && break
    tries=$((tries - 1))
    if ((tries <= 0)); then
      echo "Could not read the seeded year from $BACKEND for org ${ORGS[0]}; set YEAR to choose one" >&2
      exit 1
    fi
    sleep 2
  done
  YY=${YEAR:2:2}
}

reset() {
  local apps="" regs="" orgs=""
  for org in "${ORGS[@]}"; do
    apps+="\"$(app_id "$org")\","
    regs+="\"$(printf 'aaa%021d' "$org")\","
    orgs+="\"$org\","
  done
  echo "Clearing orgs ${ORGS[*]} from both databases"
  docker exec "$MONGO_CONTAINER" mongosh --quiet --eval "
    const apps=[${apps%,}], regs=[${regs%,}], orgs=[${orgs%,}];
    const epr=db.getSiblingDB('epr'), cm=db.getSiblingDB('epr-register-case-management');
    const requestIds=epr.accreditationChangeRequests.find({applicationId:{\$in:apps}},{_id:1}).toArray().map(r=>r._id);
    const regEntityIds=epr.registrationVersions.find({reExRegistrationId:{\$in:regs}},{entityId:1}).toArray().map(r=>r.entityId);
    const counts={
      workItems: cm.workItems.deleteMany({'payload.accreditationApplicationId':{\$in:apps}}).deletedCount,
      submissions: cm.submissions.deleteMany({_id:{\$in:requestIds}}).deletedCount,
      changeRequests: epr.accreditationChangeRequests.deleteMany({applicationId:{\$in:apps}}).deletedCount,
      payments: epr.payments.deleteMany({organisationId:{\$in:orgs}}).deletedCount,
      accreditations: epr.accreditationApplications.deleteMany({_id:{\$in:apps.map(a=>ObjectId(a))}}).deletedCount,
      versions: ['accreditationVersions','overseasSiteVersions','applicationVersions']
        .reduce((n,c)=>n+epr[c].deleteMany({registrationId:{\$in:regEntityIds}}).deletedCount,0),
      registrations: epr.registrationVersions.deleteMany({reExRegistrationId:{\$in:regs}}).deletedCount
    };
    print('  deleted', JSON.stringify(counts));"
  echo "Restarting the backend so its dev seed recreates them"
  docker compose restart "$BACKEND_SERVICE" >/dev/null
  # The reseed may be for a new year, if the backend's clock has moved on.
  use_year wait
  curl -sf --retry 30 --retry-connrefused --retry-all-errors --retry-delay 2 \
    -o /dev/null "$BACKEND/api/v1/accreditation-changes/${ORGS[0]}/$(app_id "${ORGS[0]}")"
  echo "  backend is back, seeded for $YEAR"
}

api() {
  local method=$1 path=$2 body=${3:-}
  local status
  status=$(curl -s -o "$OUT" -w '%{http_code}' -X "$method" \
    -H 'content-type: application/json' ${body:+-d "$body"} "$BACKEND$path")
  if [[ $status != 2* ]]; then
    echo "  $method $path failed: HTTP $status $(head -c 300 "$OUT")" >&2
    exit 1
  fi
}

base_for() { echo "/api/v1/accreditation-changes/$1/$(app_id "$1")/requests/current"; }

# prepare ORG "ADD SITE IDS" "UPDATE SITE IDS": the changes, ready to submit
prepare() {
  local org=$1 adds=$2 updates=$3
  local base
  base=$(base_for "$org")
  for site in $adds; do
    api POST "$base/sites" "{\"siteId\":$site}"
  done
  for site in $updates; do
    api POST "$base/sites" "{\"siteId\":$site,\"changeType\":\"update-overseas-site\"}"
    api PATCH "$base/sites/$site" "{\"contactName\":\"Updated Contact $site\"}"
  done
}

# submit ORG "ADD SITE IDS" "UPDATE SITE IDS"
submit() {
  local org=$1 adds=$2 updates=$3
  local base
  base=$(base_for "$org")
  prepare "$org" "$adds" "$updates"
  local reference=""
  [[ -n $adds ]] && reference=",\"paymentReference\":\"$(payment_reference_for "$org")\""
  api POST "$base/submit" \
    "{\"fullName\":\"Test Operator\",\"jobTitle\":\"Compliance Manager\",\"email\":\"test@defra.gov.uk\"$reference}"
}

seq_ids() { seq "$1" "$2" | tr '\n' ' '; }

submit_all() {
  echo "Submitting A, B, D to F and I to L unpaid; C ready to submit; G, H and M to Q left empty"
  submit 50030 "903002" ""
  submit 50031 "903102" ""
  prepare 50032 "" "903201"
  submit 50033 "$(seq_ids 903304 903308)" "$(seq_ids 903301 903303)"
  submit 50034 "$(seq_ids 903404 903408)" "$(seq_ids 903401 903403)"
  # 153 sites overflow the usual 900000 + (org - 50000) * 100 ids, so use their own block 912002-912154 (backend DevExporterOrg SiteIdBlock 912000)
  submit 50035 "$(seq_ids 912002 912154)" ""
  for org in 50038 50039 50040 50041; do
    local first=$((900000 + (org - 50000) * 100))
    submit "$org" "$((first + 2)) $((first + 3))" "$((first + 1))"
  done
  echo "  done"
}

status() {
  local labels=("A  1 paid (card)" "B  1 paid (bank transfer)" "C  1 free, not submitted" "D  5 paid + 3 free (card)" "E  5 paid + 3 free (bank transfer)" "F  153 paid (over limit)" "G  nothing raised (card)" "H  nothing raised (bank transfer)" "I  England (EA)" "J  Wales (NRW)" "K  Scotland (SEPA), bank transfer only" "L  Northern Ireland (NIEA), bank transfer only" "M  explore: England (EA)" "N  explore: England (EA)" "O  explore: Wales (NRW)" "P  explore: Scotland (SEPA), bank transfer only" "Q  explore: Northern Ireland (NIEA), bank transfer only")
  local i=0
  for org in "${ORGS[@]}"; do
    local app
    app=$(app_id "$org")
    curl -sf "$BACKEND/api/v1/accreditation-changes/$org/$app" | python3 -c '
import json, sys
org, app, label, front, yy, agency = sys.argv[1:7]
view = json.load(sys.stdin)
submitted = [r for r in view["requests"] if r["status"] == "Submitted"]
print(f"{org} {label}")
draft = view.get("activeRequest")
changes = len((draft or {}).get("sites") or [])
if changes:
    print(f"   ready to submit: {changes} change(s), not submitted yet")
elif not submitted:
    print("   nothing raised")
for r in submitted:
    refs = [s["caseManagementReference"] for s in r["sites"]]
    charge = r["charge"]["totalPence"] / 100
    print(f"   {refs[0]}..{refs[-1]} ({len(refs)} items), charge £{charge:,.2f}")
print(f"   dashboard: {front}/manage/{org}/R{yy}{agency}X0{org}0001PL/Plastic")
' "$org" "$app" "${labels[$i]}" "$FRONTEND" "$YY" "$(agency_for "$org")"
    curl -sf "$BACKEND/api/v1/accreditation-changes/$org/$app/payment-status" | python3 -c '
import json, sys
for r in json.load(sys.stdin):
    print("   payment:", r["state"] + ",", r["submissionReference"])'
    i=$((i + 1))
  done
}

use_year

case "${1:-all}" in
  reset) reset ;;
  status) status ;;
  all) reset; submit_all; status ;;
  *) echo "usage: $0 [all|reset|status]" >&2; exit 2 ;;
esac
