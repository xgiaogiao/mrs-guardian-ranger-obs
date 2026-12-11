#!/usr/bin/env bash
# Read-only IAM preflight: which account agency name can the cluster's cloud-service agency assume?
# Run this ON AN MRS NODE (root or omm). It needs the node metadata service and the MRS client jars.
#
#   IAM_AGENCY_ECS=<ECS_AGENCY> IAM_CANDIDATES="<ACCOUNT_AGENCY>,other-name" bash run.sh
#
# Prints one line per candidate and exits 0 as soon as one is assumable. No cluster configuration is
# touched and no credential is printed. See IamAssumeCheck.java for what it does and why it is safe.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"

java8="${JDK8_HOME:-}"
if [ -z "$java8" ]; then
  j="$(ls -d /opt/Bigdata/common/runtime0/jdk1.8*/bin/java 2>/dev/null | head -1 || true)"
  [ -n "$j" ] || { echo "JDK 8 not found; set JDK8_HOME" >&2; exit 2; }
  java8="$(dirname "$(dirname "$j")")"
fi
sp="/opt/Bigdata/client/Spark/spark/jars"
[ -d "$sp" ] || { echo "MRS client Spark jars not found at $sp" >&2; exit 2; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cp "$here/IamAssumeCheck.java" "$work/"

# mrs-obs-provider shades the Huawei SDK signer Guardian uses; the rest are its runtime dependencies.
cp="$(ls "$sp"/mrs-obs-provider-*.jar "$sp"/httpclient-*.jar "$sp"/httpcore-4*.jar "$sp"/commons-codec-*.jar \
        "$sp"/slf4j-api-*.jar "$sp"/jcl-over-slf4j-*.jar 2>/dev/null | tr '\n' ':')"
"$java8/bin/javac" -cp "$cp" -d "$work" "$work/IamAssumeCheck.java"
"$java8/bin/java" -cp "$cp:$work" IamAssumeCheck 2>&1 | grep -v '^SLF4J'
