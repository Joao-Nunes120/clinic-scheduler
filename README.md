# Distribuição concorrente de pedidos de agendamento

Protótipo desenvolvido para a unidade curricular de Programação Paralela e Concorrente. O sistema distribui pedidos de consulta de disponibilidade e de reserva por três nós de agendamento que partilham uma base de dados PostgreSQL.

- **Round Robin** distribui os pedidos ciclicamente pelos nós.
- **Heurística (`capacity-aware`)** escolhe o nó em função da capacidade estimada e do número de pedidos pendentes.

Ambas as políticas selecionam um único nó por pedido. O distribuidor não tenta outro nó após uma rejeição ou falha. A comparação direta entre políticas usa uma thread de atribuição em cada política (`RR-1` e `H-1`). As configurações `H-1`, `H-2`, `H-4` e `H-8` avaliam o efeito do número de threads na heurística.

## Estrutura do repositório

| Pasta | Conteúdo |
| --- | --- |
| `clinic-scheduler/` | Aplicação executada em cada nó, Dockerfile e Docker Compose |
| `clinic-distributor/` | Distribuidor de pedidos e configuração dos nós físicos |
| `PPC-tests/` | Cenários k6 de disponibilidade, taxa fixa e cargas mistas |
| `PPC-tests/scripts/medicoes/` | Scripts PowerShell para executar as experiências |
| `PPC-tests/scripts/analise/` | Scripts para gerar resumos a partir das medições |
| `PPC-tests/resultados/` | Dados recolhidos nas experiências |

## Montagem e pré-requisitos

- **Desktop** — executa o PostgreSQL e o distribuidor. No ambiente com containers também executa os três nós. Requer Java 21, Windows PowerShell 5.1 e Docker Desktop com Docker Compose.
- **Montagem com nós físicos** — cada nó executa noutro computador Windows com Java 21 e acede ao PostgreSQL no desktop.
- **Portátil gerador** — executa o k6 e os scripts PowerShell a partir de uma cópia de `PPC-tests`. Para as medições que controlam o desktop remotamente, instala o cliente OpenSSH no portátil e o servidor OpenSSH no desktop.
- **Análise** — usa Python 3.11 ou superior e os ficheiros de resultados. Os scripts Python usam apenas a biblioteca padrão.

Os dois módulos Java incluem o Maven Wrapper. Nos computadores usados para compilar, configura `JAVA_HOME` para o JDK 21.

## Preparar a base de dados no desktop

Na raiz do repositório, abre o PowerShell e arranca o PostgreSQL.

```powershell
cd .\clinic-scheduler
docker compose -p clinic-scheduler up -d postgres
docker exec clinic-postgres pg_isready -U clinic -d clinic_scheduler
```

Quando o PostgreSQL aceitar ligações, numa **base de dados nova**, arranca temporariamente um nó para criar o esquema com `ddl-auto=update` e carregar os dados de exemplo com o `InitialDataLoader`.

```powershell
.\mvnw.cmd spring-boot:run "-Dspring-boot.run.arguments=--app.seed-data=true"
```

Espera que termine o carregamento e termina o nó com `Ctrl+C`. Depois, aplica uma vez as restrições de reservas à BD.

```powershell
Get-Content .\src\main\resources\db\booking-constraints.sql -Raw | docker exec -i clinic-postgres psql -v ON_ERROR_STOP=1 -U clinic -d clinic_scheduler
```

O mês da agenda de exemplo é `2026-12` e pode ser definido através de `app.seed-month`. Mantém esse mês ao usar os ficheiros de carga originais. Se a BD já tiver o esquema, os dados e as restrições, passa diretamente ao arranque dos nós.

## Ambiente com containers

No desktop, na pasta `clinic-scheduler`, compila a aplicação dos nós, cria a imagem usada pelo Compose e arranca os serviços.

```powershell
.\mvnw.cmd clean package -DskipTests
docker build -t clinic-node:local .
docker compose -p clinic-scheduler up -d
```

Os três nós expõem `/node/metrics` nas portas `8081`, `8082` e `8083` do desktop. Mantém o nome de projeto `clinic-scheduler`, pois o script de calibração procura os containers `clinic-scheduler-node1-1`, `clinic-scheduler-node2-1` e `clinic-scheduler-node3-1`.

Noutro terminal, a partir da raiz do repositório, gera o JAR do distribuidor.

```powershell
cd .\clinic-distributor
.\mvnw.cmd clean package -DskipTests
```

Para experimentar o sistema manualmente, arranca o distribuidor nesse terminal.

```powershell
java -jar .\target\clinic-distributor-0.0.1-SNAPSHOT.jar
```

Por defeito, o distribuidor escuta na porta `8080`, usa `capacity-aware` com 8 threads de atribuição e encaminha pedidos para os três nós locais. A configuração encontra-se em `clinic-distributor/src/main/resources/application.properties`. Para executar as medições automatizadas, termina primeiro o distribuidor manual com `Ctrl+C`.

Para parar os serviços Docker depois dos ensaios, executa `docker compose -p clinic-scheduler down` na pasta `clinic-scheduler`.

## Ambiente com nós físicos

Arranca apenas o serviço `postgres` no desktop e prepara a BD conforme descrito acima. Cada nó físico tem de aceder à porta TCP `5432` do desktop. O desktop e o portátil gerador têm de aceder à porta TCP `8080` de cada nó. Se necessário, ajusta as regras de firewall para os endereços dessas máquinas.

Em cada nó, na pasta `clinic-scheduler`, compila e arranca a aplicação. Substitui `IP_DO_DESKTOP` pelo IP da máquina com o PostgreSQL.

```powershell
.\mvnw.cmd clean package -DskipTests
$desktopIp = 'IP_DO_DESKTOP'
java -jar .\target\clinic-scheduler-0.0.1-SNAPSHOT.jar "--spring.datasource.url=jdbc:postgresql://${desktopIp}:5432/clinic_scheduler" --spring.jpa.hibernate.ddl-auto=validate
```

Se usares credenciais diferentes das configuradas no projeto, ajusta `spring.datasource.username` e `spring.datasource.password`. Cada nó usa por defeito quatro workers e uma fila com capacidade para 100 pedidos. Mantém os nós em execução durante as medições e confirma que cada nó responde em `http://IP_DO_NO:8080/node/metrics`, substituindo `IP_DO_NO` pelo endereço correspondente.

No desktop, ajusta os endereços dos três nós em `clinic-distributor/config/fisico.properties`. Para atualizar as capacidades do distribuidor nesta montagem, usa as medianas da calibração com a BD no desktop. Compila o distribuidor na pasta `clinic-distributor` com `.\mvnw.cmd clean package -DskipTests`. Na mesma pasta, o comando de arranque manual é o seguinte.

```powershell
java -jar .\target\clinic-distributor-0.0.1-SNAPSHOT.jar --spring.config.additional-location=file:./config/fisico.properties
```

Para a calibração com **BD local**, prepara em cada nó uma instância PostgreSQL com o mesmo esquema, dados de exemplo e restrições. No comando de arranque do nó, usa o URL `jdbc:postgresql://localhost:5432/clinic_scheduler` se a instância local estiver na porta `5432`. Mede cada nó com `medir-no-bd-local.ps1`.

## Configurar a automação noutra instalação

Os scripts de políticas, cargas mistas e taxa fixa copiam um agente PowerShell para o desktop por SCP. O agente arranca e para o distribuidor em cada bloco de medições. Antes de executar estes scripts, mantém o PostgreSQL e os nós em execução e deixa a porta `8080` do desktop livre.

Na calibração, o k6 envia pedidos diretamente aos nós. O script `medir-nos.ps1` usa SSH para reiniciar os três containers antes de medir cada nó. As calibrações dos nós físicos comunicam com os nós apenas por HTTP.

Ajusta os valores no próprio script em `PPC-tests/scripts/medicoes/`.

| Scripts | Valores a ajustar |
| --- | --- |
| `medir-nos.ps1` | `$desktopIp`, `$sshUser` e `$sshKey` |
| Políticas, cargas mistas e taxa fixa em containers | `$desktopIp`, `$sshUser`, `$sshKey`, `$javaDesktop` e `$jarDesktop` |
| Políticas, cargas mistas e taxa fixa nos nós físicos | Os mesmos cinco valores, os IPs em `$urlsNos` e o caminho do ficheiro `fisico.properties` em `--spring.config.additional-location` |
| `medir-nos-fisicos.ps1` e `medir-no-bd-local.ps1` | Os IPs dos nós em `$nos` |

`$desktopIp` é o IP do desktop acessível pelo portátil. `$sshUser` é a conta no desktop e `$sshKey` é o caminho da chave privada **no portátil**. `$javaDesktop` e `$jarDesktop` são caminhos absolutos **no desktop**. Para os consultar, corre estes comandos no desktop, na pasta `clinic-distributor`, após compilar o JAR.

```powershell
(Get-Command java.exe).Source
(Resolve-Path .\target\clinic-distributor-0.0.1-SNAPSHOT.jar).Path
```

Nos scripts dos nós físicos, atualiza o caminho em `--spring.config.additional-location` para um URL como `file:C:/Projetos/clinic-scheduler/clinic-distributor/config/fisico.properties`. Se o caminho tiver espaços, protege-o com aspas no argumento passado ao Java. Atualiza também os endereços **dentro** de `fisico.properties`, pois o distribuidor lê-os desse ficheiro.

Os scripts localizam os cenários k6 e a pasta `resultados` a partir da própria localização. Podes copiar `PPC-tests` para outra pasta, desde que mantenhas a sua estrutura. Nas cargas mistas, mantém `horarios-reservas.json` junto aos cenários k6.

### Verificar o SSH

Configura o OpenSSH Server no desktop e autoriza a chave pública do portátil na conta indicada em `$sshUser`. Mantém a chave privada no portátil, fora do repositório. Instruções para [instalar o OpenSSH no Windows](https://learn.microsoft.com/en-us/windows-server/administration/openssh/openssh_install_firstuse) e [configurar a autenticação por chave](https://learn.microsoft.com/pt-pt/windows-server/administration/openssh/openssh_keymanagement).

A partir do portátil, substitui os valores pelos usados no script e testa a ligação.

```powershell
$desktopIp = 'IP_DO_DESKTOP'
$sshUser = 'UTILIZADOR_DO_DESKTOP'
$sshKey = Join-Path $env:USERPROFILE '.ssh\NOME_DA_CHAVE'
ssh -i $sshKey "$sshUser@$desktopIp" hostname
ssh -i $sshKey -o BatchMode=yes "$sshUser@$desktopIp" hostname
```

Na primeira ligação, confirma a impressão digital do servidor antes de aceitar a chave do desktop. O segundo comando deve devolver o nome do desktop sem pedir credenciais. Para a calibração dos containers, cargas mistas e ensaios a taxa fixa, confirma que essa conta consegue executar Docker na sessão SSH.

```powershell
ssh -i $sshKey -o BatchMode=yes "$sshUser@$desktopIp" docker ps
```

O portátil gerador também precisa de aceder ao desktop na porta `8080` durante os ensaios com distribuidor, às portas `8081` a `8083` do desktop quando usa containers ou à porta `8080` de cada nó físico.

## Executar as medições

No portátil gerador, entra na pasta `PPC-tests` e executa o comando correspondente. Os diretórios indicados na tabela são relativos a `PPC-tests/resultados/`.

Se estiveres na raiz do repositório, executa `cd .\PPC-tests` antes de correr os comandos da tabela.

| Experiência | Comando no PowerShell | Diretório de resultados |
| --- | --- | --- |
| Calibração dos containers | `.\scripts\medicoes\medir-nos.ps1` | `01-calibracao-nos` |
| Calibração dos nós físicos com BD remota | `.\scripts\medicoes\medir-nos-fisicos.ps1` | `06-calibracao-nos-fisicos` |
| Calibração com BD local | `.\scripts\medicoes\medir-no-bd-local.ps1 -No node1` | `06-calibracao-nos-fisicos` |
| Políticas e threads em containers | `.\scripts\medicoes\medir-politicas.ps1` | `02-politicas-threads` |
| Políticas e threads nos nós físicos | `.\scripts\medicoes\medir-politicas-fisicos.ps1` | `07-politicas-threads-fisicos` |
| Carga mista 90/10 em containers | `.\scripts\medicoes\experiencia-mista-90-10-com-limpeza.ps1` | `03-carga-mista-90-10` |
| Carga mista 50/50 em containers | `.\scripts\medicoes\experiencia-mista-50-50-com-limpeza.ps1` | `04-carga-mista-50-50` |
| Carga mista 90/10 nos nós físicos | `.\scripts\medicoes\experiencia-mista-90-10-fisicos.ps1` | `08-carga-mista-90-10-fisicos` |
| Carga mista 50/50 nos nós físicos | `.\scripts\medicoes\experiencia-mista-50-50-fisicos.ps1` | `09-carga-mista-50-50-fisicos` |
| Taxa fixa de 700 pedidos/s em containers | `.\scripts\medicoes\medir-taxa-700.ps1` | `05-taxa-700-monitorizacao` |
| Taxa fixa de 80 pedidos/s nos nós físicos | `.\scripts\medicoes\medir-taxa-fisicos.ps1 -Taxa 80` | `10-taxa-fisicos` |

Na calibração com BD local, repete o comando com `-No node2` e `-No node3`. A calibração mede os nós sequencialmente, com 8 utilizadores virtuais, 2 minutos de aquecimento por nó e 30 medições de 45 segundos.

As restantes séries completas têm três rondas e a ordem das cinco configurações varia entre rondas. Cada bloco de uma configuração tem 2 minutos de aquecimento e 10 medições de 45 segundos. Os ensaios de políticas e cargas mistas usam 24 utilizadores virtuais. Nos ensaios a taxa fixa, o aquecimento usa 500 pedidos/s em containers e 50 pedidos/s nos físicos quando a medição usa `-Taxa 80`.

Usa uma BD de teste nas cargas mistas. Os scripts removem as reservas identificadas como criadas por estes ensaios.

`medir-politicas-diagnostico.ps1` e `medir-taxa-chegada.ps1` são variantes exploratórias guardadas na pasta de scripts. A segunda está configurada para 800 pedidos/s.

### Verificar a montagem com um ensaio curto

Para validar a automação em containers com a BD de teste, corre o ensaio misto 90/10 em modo `-Teste`. Esta opção faz um bloco de RR-1 e outro de H-1, com 10 segundos de aquecimento e uma medição de 10 segundos por bloco.

```powershell
.\scripts\medicoes\experiencia-mista-90-10-com-limpeza.ps1 -Teste
```

O tempo de carga soma 40 segundos, além do arranque, recolha de métricas e limpeza de reservas. Confirma que o script anuncia a pasta de resultados e que esta contém `run-1-before.json`, `run-1-k6.json`, `run-1-after.json` e `concluido.json` nos dois blocos. Nos físicos, podes verificar a montagem com `.\scripts\medicoes\medir-politicas-fisicos.ps1 -Teste`, que tem os mesmos tempos e faz consultas de disponibilidade.

## Analisar resultados

A análise pode ser executada no desktop ou no portátil, com Python e os dados disponíveis localmente. A partir de `PPC-tests`, define `$experiencia` no próprio PowerShell antes de chamar o script.

O exemplo seguinte recalcula os resumos da comparação de políticas em containers. Se a pasta tiver outro nome, substitui o caminho na primeira linha.

```powershell
$experiencia = '.\resultados\02-politicas-threads\experiencia-20261205-232738'
python .\scripts\analise\analisar_politicas_agendamento.py "$experiencia" --saida .\analises\politicas-containers
```

Para outra série, atribui a `$experiencia` o caminho apresentado no fim da medição. Nos ensaios por ronda, aponta para a pasta que contém diretamente `ronda-1`, `ronda-2` e `ronda-3`. Na calibração, aponta para a pasta que contém diretamente os nós. Os dados originais dos containers estão em `resultados/01-calibracao-nos`. Novas medições criam uma subpasta `serie-*` nesse diretório. A calibração com BD local cria uma pasta `bd-local-*` por nó.

| Dados a analisar | Comando | Saída predefinida dentro da experiência |
| --- | --- | --- |
| Calibração dos containers | `python .\scripts\analise\analisar_calibracao.py "$experiencia"` | `resumo-calibracao.csv` e `resumo-calibracao.md` |
| Calibração dos nós físicos, com BD local ou remota | `python .\scripts\analise\analisar_calibracao_fisicos.py "$experiencia"` | `analise-calibracao/` |
| Políticas e threads | `python .\scripts\analise\analisar_politicas_agendamento.py "$experiencia"` | `runs.csv`, `resumo_configuracao.csv` e `resumo_ronda.csv` |
| Carga mista 90/10 ou 50/50 | `python .\scripts\analise\analisar_mista_90_10.py "$experiencia"` | `analise-90-10/` |
| Taxa fixa com containers ou nós físicos | `python .\scripts\analise\analisar_taxa.py "$experiencia"` | `analise-700/` |

`analisar_mista_90_10.py` lê os contadores comuns aos dois cenários de carga mista. Os scripts de políticas, cargas mistas e taxa fixa aceitam `--saida` para gerar os resumos noutra pasta. Escolhe uma saída por série para preservar os resumos existentes. Os restantes escrevem na pasta recebida. O auxiliar `.\scripts\analise\analisar-calibracao.ps1` lê a organização original com os nós diretamente em `resultados/01-calibracao-nos`.

Os scripts de análise de carga mista e de taxa fixa verificam a estrutura da série completa. Se receberem dados de um ensaio curto, geram o resumo das medições disponíveis e registam os blocos ou as medições em falta em `problemas.txt`.

### Interpretação dos ensaios a taxa fixa

As taxas de 700 e 80 pedidos/s são valores configurados no gerador. Em algumas medições, o k6 registou iterações não iniciadas, pelo que a taxa efetivamente oferecida variou. Consulta também a taxa de falhas e o débito de pedidos bem-sucedidos ao interpretar os resultados.

Na montagem física, o Docker recolhe CPU e memória do PostgreSQL no desktop. É esperado que a análise assinale a ausência de amostras Docker para os três nós que correm noutros computadores.

Nos ensaios a 700 pedidos/s, valores do p95 da espera pela resposta próximos de 25 segundos são compatíveis com o limite de tempo das chamadas do distribuidor aos nós. Os dados guardados não identificam quantos pedidos atingiram esse limite nem a causa exata da degradação. A repetição exploratória de H-1 deve ser analisada separadamente da série completa.
