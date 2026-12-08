import http from 'k6/http';
import { check } from 'k6';
import { Counter } from 'k6/metrics';

// A lista foi criada no mesmo diretório que este ficheiro.
const horarios = JSON.parse(
    open('./horarios-reservas.json').replace(/^\uFEFF/, '')
);

if (!Array.isArray(horarios) || horarios.length === 0) {
    throw new Error('A lista de horarios está vazia ou é inválida.');
}

const baseUrl = __ENV.BASE_URL;

if (!baseUrl) {
    throw new Error('Falta definir BASE_URL.');
}

const consultas = new Counter('consultas');
const tentativasReserva = new Counter('reservas_tentadas');
const reservasCriadas = new Counter('reservas_criadas');
const conflitos = new Counter('reservas_conflito');
const outrosErrosReserva = new Counter('reservas_outros_erros');

export const options = {
    vus: 1,
    iterations: 10,
    discardResponseBodies: true,
};

export default function () {
    // Com 10 iterações: 9 consultas e 1 tentativa de reserva.
    if (__ITER % 10 !== 9) {
        const resposta = http.get(
            `${baseUrl}/availability?serviceId=1&month=2026-12`,
            { tags: { name: 'GET /availability' } }
        );

        consultas.add(1);

        check(resposta, {
            'consulta: status 200': (r) => r.status === 200,
        });

        return;
    }

    const indice = Math.floor(Math.random() * horarios.length);
    const inicio = horarios[indice];

    const corpo = JSON.stringify({
        serviceId: 1,
        startTime: inicio,
        clientName: 'Teste PPC curto',
        clientEmail: 'teste-curto@ppc-teste.invalid',
    });

    const resposta = http.post(
        `${baseUrl}/bookings`,
        corpo,
        {
            headers: { 'Content-Type': 'application/json' },
            tags: { name: 'POST /bookings' },
        }
    );

    tentativasReserva.add(1);

    if (resposta.status === 201) {
        reservasCriadas.add(1);
    } else if (resposta.status === 409) {
        conflitos.add(1);
    } else {
        outrosErrosReserva.add(1);
    }

    check(resposta, {
        'reserva: criada ou conflito': (r) =>
            r.status === 201 || r.status === 409,
    });

    console.log(`Reserva: horario=${inicio}, HTTP=${resposta.status}`);
}