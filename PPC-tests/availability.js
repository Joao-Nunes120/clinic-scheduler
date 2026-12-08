import http from 'k6/http';
import { check } from 'k6';
import { Counter, Trend } from 'k6/metrics';

const baseUrl = __ENV.BASE_URL;

if (!baseUrl) {
    throw new Error('Falta definir BASE_URL.');
}

const successfulRequests = new Counter('successful_requests');
const successfulLatency = new Trend('successful_latency_ms', true);

export const options = {
    vus: 8,
    duration: '45s',
    discardResponseBodies: true,
    summaryTrendStats: ['avg', 'med', 'p(95)', 'max'],
    thresholds: {
        http_req_failed: ['rate<0.01'],
    },
};

export default function () {
    const response = http.get(
        `${baseUrl}/availability?serviceId=1&month=2026-12`,
        {
            timeout: '35s',
            tags: { name: 'GET /availability' },
        }
    );

    const success = response.status === 200;

    check(response, {
        'status 200': () => success,
    });

    successfulRequests.add(success ? 1 : 0);

    if (success) {
        successfulLatency.add(response.timings.duration);
    }
}