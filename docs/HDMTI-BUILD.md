# HDMTIDesk: gerar os instaladores para Windows

O mesmo código gera dois programas, escolhidos por `HDMTI_VARIANT`:

| | Cliente | Suporte |
|---|---|---|
| Arquivo | `HDMTIDesk-Cliente-<versão>-x64-install.exe` | `HDMTIDesk-Suporte-<versão>-x64-install.exe` |
| Nome interno | `HdmtiDesk` | `HdmtiDeskSuporte` |
| Conexões | só recebe | só conecta |
| Senha permanente padrão | sim (hash com salt) | não |

## Variáveis

| Variável | Obrigatória | Uso |
|---|---|---|
| `HDMTI_VARIANT` | sim | `cliente` ou `suporte` (o workflow define) |
| `HDMTI_SERVER_KEY` | sim | chave pública do servidor |
| `HDMTI_DEFAULT_PASSWORD` | só no Cliente | senha permanente padrão; `build.py` a troca por hash + salt |
| `HDMTI_PACKAGE_PASSWORD` | só no Cliente | criptografa o instalador; 16 caracteres ou mais, só letras, números, `-` e `_` |
| `HDMTI_ID_SERVER`, `HDMTI_RELAY_SERVER`, `HDMTI_API_SERVER` | não | trocam os servidores definidos em `src/hdmti.rs` |

Nunca grave esses valores no repositório. No GitHub, use *Settings > Secrets and variables > Actions*.

## Onde gerar

O instalador do Cliente leva o hash da senha, e no RustDesk quem tem esse hash consegue entrar nas
máquinas. Como este repositório é público, ele sai do build em um `.7z` criptografado com
`HDMTI_PACKAGE_PASSWORD` (abra com o 7-Zip). Trate o `.exe` como uma senha: não o publique em links
abertos. Para trocar a senha, mude o secret, gere de novo e atualize as máquinas.

Em *Actions > HdmtiDesk Windows > Run workflow*, escolha a branch. Os dois instaladores ficam nos
artefatos da execução.
