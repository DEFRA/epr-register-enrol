#!/usr/bin/env bash
# RA-600: reset the GOV.UK Pay manual test data on the local stack, then submit
# one unpaid in-year change application per scenario, ready to pay.
#
#   scripts/payment-test-data.sh          reset, then set up A to F (the default)
#   scripts/payment-test-data.sh reset    clear only: the orgs come back fresh, nothing submitted
#   scripts/payment-test-data.sh status   show where each scenario's payment stands
#
# Each scenario has its own dev org (backend DevExporterOrg.PaymentScenarios):
#   50030 A  1 paid change, to pay by card
#   50031 B  1 paid change, to pay by bank transfer (duly made in Case Management)
#   50032 C  1 free change (an ORS update), ready but not submitted: submit it and see there's no payment step
#   50033 D  5 paid and 3 free changes, to pay by card
#   50034 E  5 paid and 3 free changes, to pay by bank transfer
#   50035 F  20 paid changes: £6,560, over the £5,000 card limit
#   50036 G  nothing raised: 5 accredited and 5 registered ORSs, to pay by card
#   50037 H  nothing raised: 5 accredited and 5 registered ORSs, to pay by bank transfer
#
# A, B and D to F get one submitted, unpaid application each, to pay later. C
# gets its change made but not submitted. G and H are left with nothing raised,
# to add sites, submit and pay straight through.
#
# Reset deletes only these orgs' data, in both databases: change requests,
# payments, accreditation, registration and their domain-model versions in the
# operator backend's; work items and submissions in Case Management's. Then the
# backend restarts and its dev seed puts the orgs back as new.
set -euo pipefail

cd "$(dirname "$0")/.."

BACKEND=${BACKEND:-http://localhost:8080}
FRONTEND=${FRONTEND:-http://localhost:3000}
MONGO_CONTAINER=${MONGO_CONTAINER:-epr-register-enrol-mongodb-1}
BACKEND_SERVICE=epr-register-enrol-backend
YEAR=${YEAR:-$(date +%Y)}
YY=${YEAR:2:2}
ORGS=(50030 50031 50032 50033 50034 50035 50036 50037)

app_id() { printf 'a%s%019d' "$YEAR" "$1"; }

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
  curl -sf --retry 30 --retry-connrefused --retry-all-errors --retry-delay 2 \
    -o /dev/null "$BACKEND/api/v1/accreditation-changes/${ORGS[0]}/$(app_id "${ORGS[0]}")"
  echo "  backend is back"
}

api() {
  local method=$1 path=$2 body=${3:-}
  local status
  status=$(curl -s -o /tmp/payment-test-data.out -w '%{http_code}' -X "$method" \
    -H 'content-type: application/json' ${body:+-d "$body"} "$BACKEND$path")
  if [[ $status != 2* ]]; then
    echo "  $method $path failed: HTTP $status $(head -c 300 /tmp/payment-test-data.out)" >&2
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
  [[ -n $adds ]] && reference=",\"paymentReference\":\"PR/PK/EXP/$org\""
  api POST "$base/submit" \
    "{\"fullName\":\"Test Operator\",\"jobTitle\":\"Compliance Manager\",\"email\":\"test@defra.gov.uk\"$reference}"
}

seq_ids() { seq "$1" "$2" | tr '\n' ' '; }

submit_all() {
  echo "Submitting A, B and D to F unpaid; C ready to submit; G and H left empty"
  submit 50030 "903002" ""
  submit 50031 "903102" ""
  prepare 50032 "" "903201"
  submit 50033 "$(seq_ids 903304 903308)" "$(seq_ids 903301 903303)"
  submit 50034 "$(seq_ids 903404 903408)" "$(seq_ids 903401 903403)"
  submit 50035 "$(seq_ids 903502 903521)" ""
  echo "  done"
}

status() {
  local labels=("A  1 paid (card)" "B  1 paid (bank transfer)" "C  1 free, not submitted" "D  5 paid + 3 free (card)" "E  5 paid + 3 free (bank transfer)" "F  20 paid (over limit)" "G  nothing raised (card)" "H  nothing raised (bank transfer)")
  local i=0
  for org in "${ORGS[@]}"; do
    local app
    app=$(app_id "$org")
    curl -sf "$BACKEND/api/v1/accreditation-changes/$org/$app" | python3 -c '
import json, sys
org, app, label, front, yy = sys.argv[1:6]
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
print(f"   dashboard: {front}/manage/{org}/R{yy}EX0{org}0001PL/Plastic")
' "$org" "$app" "${labels[$i]}" "$FRONTEND" "$YY"
    curl -sf "$BACKEND/api/v1/accreditation-changes/$org/$app/payment-status" | python3 -c '
import json, sys
for r in json.load(sys.stdin):
    print("   payment:", r["state"] + ",", r["submissionReference"])'
    i=$((i + 1))
  done
}

case "${1:-all}" in
  reset) reset ;;
  status) status ;;
  all) reset; submit_all; status ;;
  *) echo "usage: $0 [all|reset|status]" >&2; exit 2 ;;
esac
