## Resultados preliminares: threads de atribuição

| Threads na heurística | Débito mediano (pedidos/s) | p95 mediano (ms) | Falhas HTTP |
|---:|---:|---:|---:|
| 1 | 389,8 | 93,3 | 0% |
| 2 | 421,0 | 81,0 | 0% |
| 4 | 426,1 | 78,9 | 0% |
| 8 | 426,0 | 80,8 | 0% |

Cada configuração foi testada com 24 utilizadores virtuais do k6 a repetir consultas de disponibilidade durante 45 segundos. Antes das medições, foi feito um aquecimento de 2 minutos. Seguiram-se seis execuções por configuração. O débito e o p95 foram obtidos separadamente em cada execução; a tabela apresenta a mediana dos seis valores de cada métrica. Assim, «p95 mediano» é a mediana de seis p95, não o p95 calculado sobre todos os pedidos em conjunto. Todas as execuções registaram 0% de falhas HTTP.

As configurações foram medidas pela ordem 1, 2, 4 e 8 threads. Como esta ordem não foi alternada, os resultados ainda podem refletir diferenças no estado do sistema entre configurações.

o professor disse que ainda esta muito sintético e que tenho que variar mais coisas, cliente heterogenos, contencao no servidor, alterar os utilziadores virtuais pode estar smp a mandar ao ponto de sobrecarregar por ser assincrono, fazer taxas diferentes com burts mais alto, variar o tipo de peddios etc, mas pronto queria so garantir que estava tudo bem na implementacao antes de avancar. Aconselhou tbm fazer 30 runs em cada conjuntos de variaveis. ns ainda se trato efertivamente dos timeouts e dos retrys. ele disse que tnh mt por onde investiagr e que qnt mais a fundo formos melhor vai ser para nos pq e mais provavel 


correr os experimentos com tudo fechado no desktop 