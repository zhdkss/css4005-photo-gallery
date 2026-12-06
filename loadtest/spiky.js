// k6 load test for traffic_pattern = spiky: short idle baseline, two sharp spikes.
//   k6 run -e URL=$(scripts/alb-url.sh) --out csv=evidence/k6.csv loadtest/spiky.js
// Watch during the run:  scripts/kctl.sh get hpa -n photo-gallery -w   and the
// Grafana / CloudWatch dashboards (pods + nodes scale out, then back in).
import http from "k6/http";
import { check, sleep } from "k6";

// -e SHORT=1: one 4-minute spike for the demo video (docs/DEMO.md); default: the full test.
const FULL = [
  { duration: "1m", target: 5 },    // baseline
  { duration: "20s", target: 120 }, // spike 1
  { duration: "4m", target: 120 },
  { duration: "20s", target: 5 },   // drop
  { duration: "3m", target: 5 },
  { duration: "20s", target: 150 }, // spike 2
  { duration: "4m", target: 150 },
  { duration: "30s", target: 0 },
];
const SHORT = [
  { duration: "20s", target: 120 },
  { duration: "3m", target: 120 },
  { duration: "30s", target: 0 },
];

export const options = {
  insecureSkipTLSVerify: true, // self-signed ALB certificate (ADR-0004)
  scenarios: {
    spiky: {
      executor: "ramping-vus",
      startVUs: 0,
      stages: __ENV.SHORT ? SHORT : FULL,
    },
  },
  thresholds: {
    http_req_failed: ["rate<0.01"],
    http_req_duration: ["p(95)<1500"],
  },
};

const URL = __ENV.URL;

export default function () {
  const r = Math.random();
  let res;
  if (r < 0.6) {
    res = http.get(`${URL}/`); // gallery page (DB query + HTML)
  } else if (r < 0.9) {
    res = http.get(`${URL}/api/items?limit=50`);
  } else {
    res = http.post(`${URL}/api/items`, JSON.stringify({ title: `load ${__VU}-${__ITER}`, description: "k6" }), {
      headers: { "content-type": "application/json" },
    });
  }
  check(res, { "status < 500": (x) => x.status < 500 });
  sleep(0.2);
}
