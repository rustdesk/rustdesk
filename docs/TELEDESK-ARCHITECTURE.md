# TeleDesk — arquitetura inicial

> Documento de planejamento. Não altera o comportamento do cliente nem a infraestrutura de produção.

## Objetivo

Construir uma solução de suporte remoto da Telemedicina da Bahia baseada no fork do RustDesk, mantendo a capacidade de acompanhar atualizações upstream e separando a experiência do cliente da experiência da equipe técnica.

## Produtos

### TeleDesk Cliente

- Distribuição para Windows e Linux, priorizando Windows.
- Na primeira configuração/instalação, solicita somente o nome do cliente.
- Usa endpoints e chave pública do servidor TeleDesk já definidos no build; não exige configuração manual de rede.
- Gera/usa a identidade própria do dispositivo no cliente e registra o equipamento no plano de gerenciamento.
- Não recebe privilégios administrativos do painel nem permite acesso remoto não autorizado.

### TeleDesk Técnico

- Distribuição separada para Windows e Linux.
- Login individual de técnico; MFA deverá ser suportado pelo plano de gerenciamento.
- Consulta dinamicamente clientes e dispositivos pela API. A lista não será compilada dentro do instalador.
- Permite localizar dispositivos e iniciar sessões respeitando autenticação, autorização e consentimento configuráveis.
- Registra eventos de acesso e ações administrativas para auditoria.

## Cadastro automático

1. O instalador Cliente coleta o nome da organização.
2. O cliente normaliza o nome para busca, preservando também o nome de exibição.
3. A API cria a organização automaticamente quando ainda não existir; não há fila de aprovação manual.
4. O dispositivo gera uma identidade/chave própria e é associado à organização.
5. O cliente envia heartbeat e estado de conectividade.
6. O TeleDesk Técnico consulta a API e atualiza a lista sem reinstalação.

O nome não é uma identidade confiável: nomes iguais, variações de grafia e tentativas de cadastro indevido precisam ser tratados. A API deverá aplicar normalização, rate limiting, idempotência e trilha de auditoria. A criação automática de uma organização não concede acesso remoto; o acesso continua sujeito à autenticação do técnico e às permissões/consentimento do dispositivo.

## Plano de gerenciamento

Serviço independente do protocolo RustDesk, inicialmente planejado com:

- API autenticada para organizações, dispositivos, usuários técnicos e auditoria.
- PostgreSQL para metadados do plano de controle.
- Heartbeat/estado online e última atividade.
- Autorização por organização e função.
- Registro de sessões e ações administrativas.

O banco do plano de gerenciamento não deve armazenar senhas de acesso remoto em texto claro nem substituir a identidade criptográfica nativa do RustDesk.

## Infraestrutura de conexão

Manter o servidor HBBS/HBBR atual em funcionamento durante o desenvolvimento. Preparar uma implantação isolada no namespace Kubernetes `teledesk`, sem migração ou troca de DNS até validar:

- Persistência da chave e dos dados do servidor.
- Portas TCP/UDP exigidas pelo RustDesk.
- Exposição externa, firewall e regras de rede.
- Conectividade direta e fallback via relay.
- Backup e procedimento de rollback.

Não usar a tag `latest` em produção; fixar versão/imagem validada.

## Estratégia de código e releases

- `master` permanece como linha de atualização do fork.
- Trabalho do produto em branches e PRs; nenhuma alteração direta em `master`.
- Separar configuração de marca, endpoints e variantes de distribuição.
- Gerar instaladores Cliente e Técnico a partir de builds reproduzíveis, com configurações distintas.
- Windows primeiro para distribuição; Linux coberto desde o início no desenho e validado em CI.
- Validar CI, testes, assinatura e atualização antes de publicar releases.

## Licenças e cadeia de suprimentos

Antes de distribuir binários, revisar a licença do RustDesk, submódulos e dependências, preservar avisos e disponibilizar o código-fonte correspondente quando exigido. A personalização visual não remove obrigações de licenciamento nem permite remover avisos obrigatórios.

## Fases propostas

1. Auditoria do fork, submódulos, licenças, workflows e pontos de configuração.
2. Especificação da API e modelo de dados multiempresa.
3. Protótipo do cadastro automático e heartbeat.
4. Configuração do servidor próprio em ambiente isolado.
5. Personalização visual e variantes Cliente/Técnico.
6. Instaladores Windows/Linux, testes, assinatura e rollout gradual.

## Fora do escopo desta etapa

- Alterar ou desligar os containers atuais.
- Migrar DNS ou portas de produção.
- Publicar instaladores para usuários finais.
- Implementar acesso remoto sem autenticação, consentimento ou auditoria.
