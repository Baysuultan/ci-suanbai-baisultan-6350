// Spike test for the "spiky" traffic pattern.
//   k6 run -e BASE_URL=https://<alb-dns> scripts/k6/spike.js
// Watch meanwhile:  kubectl -n campus get hpa -w   and   kubectl get nodes -w
import http from 'k6/http';
import { check, sleep } from 'k6';

const BASE = __ENV.BASE_URL;

export const options = {
  insecureSkipTLSVerify: true, // self-signed certificate on the ALB (ADR 0004)
  scenarios: {
    spike: {
      executor: 'ramping-vus',
      startVUs: 0,
      stages: [
        { duration: '1m', target: 10 }, // baseline
        { duration: '30s', target: 300 }, // spike
        { duration: '5m', target: 300 }, // hold: HPA, then ASG scale out
        { duration: '30s', target: 10 }, // drop
        { duration: '8m', target: 10 }, // scale-in (HPA 5 min stabilisation)
        { duration: '30s', target: 0 },
      ],
    },
  },
  thresholds: {
    http_req_failed: ['rate<0.02'],
    http_req_duration: ['p(95)<1500'],
  },
};

export function setup() {
  const pois = ['Main library', 'Canteen', 'Gym', 'Block A entrance', 'Parking'];
  pois.forEach((t) => http.post(`${BASE}/api/items`, JSON.stringify({ title: t, description: 'campus POI' }),
    { headers: { 'content-type': 'application/json' } }));
}

export default function () {
  const r = Math.random();
  let res;
  if (r < 0.7) res = http.get(`${BASE}/api/items?limit=20`);
  else if (r < 0.9) res = http.get(`${BASE}/`);
  else res = http.post(`${BASE}/api/items`, JSON.stringify({ title: `POI ${__VU}-${__ITER}`, description: 'k6' }),
    { headers: { 'content-type': 'application/json' } });
  check(res, { 'status < 500': (x) => x.status < 500 });
  sleep(0.2);
}
