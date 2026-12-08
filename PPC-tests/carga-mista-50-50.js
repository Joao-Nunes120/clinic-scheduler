import http from 'k6/http';
import { check } from 'k6';
import { Counter, Trend } from 'k6/metrics';

const horarios = JSON.parse(open('./horarios-reservas.json').replace(/^\uFEFF/, ''));
const baseUrl = __ENV.BASE_URL;
const runId = __ENV.RUN_ID;

if (!baseUrl || !runId || !/^[a-z0-9-]+$/.test(runId)) {
  throw new Error('Defina BASE_URL e RUN_ID (minusculas, numeros ou hifen).');
}

if (!Array.isArray(horarios) || !horarios.length) {
  throw new Error('Lista de horarios vazia.');
}

const consulta = new Counter('consultas_tentadas');
const consultaOk = new Counter('consultas_ok');
const reserva = new Counter('reservas_tentadas');
const criada = new Counter('reservas_criadas');
const conflito = new Counter('reservas_conflito');
const erro = new Counter('reservas_outros_erros');

const tempoConsulta = new Trend('consulta_sucesso_ms', true);
const tempoReserva = new Trend('reserva_sucesso_ms', true);

export const options = {
  discardResponseBodies: true,
  summaryTrendStats: ['avg', 'med', 'p(95)', 'max'],
};

export default function () {
  if (Math.random() < 0.5) {
    consulta.add(1);

    const r = http.get(
      `${baseUrl}/availability?serviceId=1&month=2026-12`,
      { timeout: '35s', tags: { name: 'GET /availability' } }
    );

    if (r.status === 200) {
      consultaOk.add(1);
      tempoConsulta.add(r.timings.duration);
    }

    check(r, { 'consulta 200': (x) => x.status === 200 });
  } else {
    reserva.add(1);

    const horario = horarios[Math.floor(Math.random() * horarios.length)];

    const body = JSON.stringify({
      serviceId: 1,
      startTime: horario,
      clientName: 'Teste PPC',
      clientEmail: `${runId}@ppc-teste.invalid`,
    });

    const r = http.post(`${baseUrl}/bookings`, body, {
      timeout: '35s',
      headers: { 'Content-Type': 'application/json' },
      tags: { name: 'POST /bookings' },
    });

    if (r.status === 201) {
      criada.add(1);
      tempoReserva.add(r.timings.duration);
    } else if (r.status === 409) {
      conflito.add(1);
    } else {
      erro.add(1);
    }

    check(r, { 'reserva 201 ou 409': (x) => x.status === 201 || x.status === 409 });
  }
}