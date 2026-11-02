# Adoptar capri en un proyecto

Tiempo estimado: 30 minutos. Necesitas ser admin del repo (y de la organización para la GitHub App).

## 1. Publicar capri (una vez por organización)

1. Sube este repo a la organización, por ejemplo `ORG/capri`, y crea el tag de versión:
   `git tag v0 && git push origin v0`.
2. Si `ORG/capri` es privado: **Settings → Actions → General → Access** → "Accessible from
   repositories in the organization". Sin esto, los otros repos no pueden usar sus acciones.

## 2. Crear la identidad del bot (una vez por organización)

Recomendado: una **GitHub App**. Sus tokens duran una hora, sus permisos son mínimos, no ocupa
asiento y sus PRs disparan el CI (los PRs creados con `GITHUB_TOKEN` no lo hacen).

1. **Settings de la organización → Developer settings → GitHub Apps → New GitHub App**
   - Nombre: `capri-bot` (o el que quieras; así firmará los commits: `capri-bot[bot]`).
   - Homepage: la URL de `ORG/capri`. Webhook: desactivado.
   - Permisos del repositorio:
     - Contents: **Read and write**
     - Issues: **Read and write**
     - Pull requests: **Read and write**
     - Metadata: Read (obligatorio)
     - **No** des `Workflows`: así el bot no puede modificar `.github/workflows` aunque quisiera.
   - "Where can this GitHub App be installed?": Only on this account.
2. Crea la app, anota el **Client ID** y genera una **private key** (.pem).
3. **Install App** → elige los repos donde trabajará capri.

Alternativa: una cuenta de usuario para el bot (como `robobun` en Bun) con un token de acceso
personal fine-grained con los mismos permisos. Ocupa un asiento y el token no caduca solo.

## 3. Secrets y variables del proyecto

En el repo del proyecto (o a nivel organización), **Settings → Secrets and variables → Actions**:

| Tipo | Nombre | Valor |
|---|---|---|
| Variable | `CAPRI_APP_CLIENT_ID` | Client ID de la GitHub App |
| Secret | `CAPRI_APP_PRIVATE_KEY` | contenido completo del `.pem` |
| Secret | `ANTHROPIC_API_KEY` | API key de un workspace dedicado a capri en Claude Console |
| Secret (alternativa) | `CAPRI_BOT_TOKEN` | token del usuario bot, si no usas App |
| Secret (alternativa) | `CLAUDE_CODE_OAUTH_TOKEN` | `claude setup-token`, si usas una suscripción en vez de API key |

En Claude Console crea un workspace `capri` con su propia key y un **límite de gasto mensual**: si
algo entra en un bucle o una key se filtra, el daño queda acotado.

## 4. Instalar en el proyecto

```bash
./init.sh --capri-repo ORG/capri --ref v0 ../mi-proyecto
```

Revisa `.capri/config.yml`:
- **setup / lint / test** de cada entorno: deben funcionar en una máquina limpia, sin base de datos
  ni servicios (capri corre los tests unitarios; los de integración déjalos fuera).
- **forbidden**: lo que el bot nunca debe tocar (despliegue, infraestructura, secretos).
- **sensitive**: lo que puede tocar pero requiere revisión cuidadosa (migraciones, auth, cobros).
- **instructions**: el `CLAUDE.md` de cada entorno. Es lo que más mejora la calidad de los PRs.

Commitea `.capri/config.yml` y `.github/workflows/capri.yml` en una rama y abre un PR: el job
`check` corre ahí mismo y te dice si los comandos funcionan en CI.

## 5. Proteger la rama principal

**Settings → Rules → Rulesets → New branch ruleset** sobre la rama principal:
- Require a pull request before merging, con al menos **1 aprobación**.
- Require status checks to pass: **`check`**.
- Block force pushes.

capri nunca mergea; con esto, nadie puede saltarse la revisión humana.

## 6. Primera prueba

1. Crea un issue con un bug pequeño y reproducible (el triage comentará en un minuto).
2. Ponle la etiqueta `capri:fix`.
3. capri comenta "Estoy en ello" con el enlace al run. En unos minutos tendrás:
   - un PR borrador `capri/issue-N` con causa raíz y tabla de verificación, revisado por capri; o
   - un comentario explicando qué falta o por qué no pudo.
4. Deja comentarios en el PR y escribe `/capri` para que los atienda en un commit nuevo.

## Operación

- **Costo:** cada run deja el costo en el pie de sus comentarios y en el resumen del job.
- **Calidad:** mira cuántos PRs de capri se mergean sin cambios y cuántos terminan en
  `capri:needs-human`. Ajusta `CLAUDE.md`, `forbidden` y los prompts según lo que veas.
- **Actualizar capri:** mueve el tag en `ORG/capri`, o cambia `@v0` por la versión nueva en el workflow
  del proyecto.
