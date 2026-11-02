# capri

Plantilla para que un proyecto trabaje con agentes de IA como un integrante más del equipo:
toman issues, abren PRs verificados, revisan PRs y hacen triage, con la identidad de un bot
y siempre con una persona aprobando antes del merge.

La lógica vive aquí (acciones de GitHub + scripts + prompts). Cada proyecto solo añade
`.capri/config.yml` con su stack y un workflow que llama a estas acciones. Mejorar capri mejora
todos los proyectos que lo usan.

## Cómo trabaja

```
issue nuevo ──▶ triage ──▶ etiquetas, duplicados, "¿lo puede hacer capri?"
                               │
            persona pone capri:fix (o comenta /capri en el PR)
                               ▼
              ┌──── job del agente (sin permisos de escritura) ────┐
              │ setup del stack → Claude Code resuelve → verify:   │
              │  · test que reproduce el bug: falla sin el arreglo │
              │    y pasa con él (capri lo comprueba solo)         │
              │  · lint + tests de cada entorno tocado             │
              │  · rutas prohibidas, tamaño máximo                 │
              └────────────────────┬────────────────────────────────┘
                                   ▼  (artefacto: parche + reporte)
              job publish (identidad del bot, nunca corre código):
                 ✅ rama capri/issue-N + PR borrador con causa raíz y verificación
                 ❌ comentario claro: qué falta, qué falló, qué preguntar
                                   ▼
        review adversarial de capri + check (CI) ──▶ una persona aprueba la intención ──▶ merge
                                   ▲
        feedback en el PR + /capri ┘ (capri sigue sobre la misma rama, como una persona)
```

| Tarea | Se dispara con | Resultado |
|---|---|---|
| `check` | cada PR y push a la rama principal | CI: setup, lint y tests de los entornos afectados |
| `fix` | etiqueta `capri:fix` en un issue, `/capri …` en un PR de capri, o a mano | PR verificado, o un comentario que explica por qué no |
| `review` | PR abierto o listo para revisión (también los de capri) | revisión con comentarios en línea; nunca aprueba ni bloquea |
| `triage` | issue nuevo | tipo, entornos, etiquetas, posible duplicado, info faltante |
| `hygiene` | cada día | cierra los PRs de capri sin actividad |

Inspiración: el [rediseño de source control de Anthropic](https://www.anthropic.com/engineering/redesigning-source-control)
(revisión adversarial de agentes + humanos revisando la intención) y la automatización del repo de
[Bun](https://github.com/oven-sh/bun/tree/main/.github/workflows) (`robobun`, prompts versionados, etiqueta `slop`).

## Por qué confiar en sus PRs

- **No se cree el reporte del agente.** Después de que Claude termina, capri revierte el arreglo y
  corre el test de reproducción: si pasa sin el arreglo, no reproduce el bug y no hay PR. Luego
  corre lint y tests de cada entorno tocado. Es la lista de Bun para detectar "AI slop" convertida
  en chequeos automáticos.
- **Puede decir "no".** Si falta información, pregunta (`capri:needs-info`); si no puede, lo explica
  (`capri:needs-human`). Un PR especulativo cuenta como fallo, no como éxito.
- **Cola limitada.** No abre más de `limits.max_open_prs` PRs a la vez: el cuello de botella es la
  revisión humana, no la escritura de código.

## Modelo de seguridad

- **Separación de privilegios.** El job del agente corre con un `GITHUB_TOKEN` de solo lectura, con
  el checkout sin credenciales y sin herramientas de red. Todo lo que escribe en GitHub lo hace
  otro job, con el token del bot, a partir de archivos, y sin ejecutar código del proyecto.
- **El texto de issues y PRs se trata como dato, no como instrucciones** (los prompts lo dicen
  explícitamente). Solo quien tiene permiso de triage puede poner `capri:fix`, y solo
  OWNER/MEMBER/COLLABORATOR pueden usar `/capri`.
- **Rutas prohibidas** que capri rechaza aunque el agente las toque: siempre `.github/workflows/**`
  y `.capri/**`, además de las que configures (`.env`, claves...). La GitHub App no necesita el
  permiso `workflows`, así que tampoco podría cambiarlos.
- **La revisión lee la config de la rama principal**, no la del PR que revisa.
- **Nunca mergea.** Protege la rama principal: aprobación humana obligatoria y el check `check` en verde.
- **Topes**: presupuesto en USD y timeout por tarea (`max_budget_usd`, `timeout_minutes`).

El agente tiene acceso a `ANTHROPIC_API_KEY` mientras trabaja. Si te preocupa la exfiltración por
prompt injection, usa una key de un workspace dedicado con límite de gasto (ver `docs/adopcion.md`).

## Configuración (`.capri/config.yml`)

`capri init` la genera detectando el stack; luego se ajusta a mano. Lo que no pongas toma el valor
de [`defaults.json`](defaults.json).

```yaml
version: 1
language: es                      # idioma de PRs, comentarios y revisiones

environments:                     # una entrada por cada parte del repo con su propio stack
  - name: api
    path: api                     # "." si el repo es un solo proyecto
    instructions: api/.claude/CLAUDE.md
    runtime: { node: "24" }       # node, bun, python, go, php
    setup: npm install -g pnpm@11.1.2 && pnpm install --frozen-lockfile
    lint: pnpm run lint           # opcional
    test: pnpm run test           # obligatorio
    allowed_bash: [pnpm, node]    # comandos extra que el agente puede correr

paths:
  forbidden: [".github/**", ".capri/**", "**/.env", "**/.env.*"]
  sensitive: ["api/drizzle/**"]   # se permiten, pero el PR lleva capri:sensitive

fix:    { model: claude-opus-5-5, effort: high, max_budget_usd: 5, timeout_minutes: 45, draft: true }
review: { enabled: true, model: claude-opus-5-5, max_budget_usd: 2, max_findings: 8 }
triage: { enabled: true, model: claude-opus-5-5, effort: medium, auto_fix: false,
          allowed_labels: [bug, enhancement, question, documentation] }
limits: { max_open_prs: 5, max_changed_lines: 600, stale_days: 21 }
verify: { require_repro: true, timeout_minutes: 20 }
claude_code: { version: latest }  # fíjala a una versión concreta en producción
```

Las listas (`forbidden`, `allowed_labels`...) reemplazan a las de por defecto, no se suman.

## Adoptar capri en un proyecto

```bash
./init.sh --capri-repo ORG/capri --ref v0 ../mi-proyecto
```

Luego sigue [docs/adopcion.md](docs/adopcion.md): GitHub App del bot, secrets, protección de rama
y la primera prueba.

## Estructura

```
actions/agent     corre una tarea con Claude Code (sin permisos de escritura)
actions/publish   actúa en GitHub con la identidad del bot
actions/check     CI según la config
actions/hygiene   limpieza diaria
lib/              scripts bash de cada paso
prompts/          instrucciones de cada tarea (versionadas: cámbialas por PR)
template/         workflow que init copia al proyecto
tests/            pruebas locales de los scripts
```

## Desarrollo

```bash
tests/run.sh      # prueba verify, config, init y prompts sobre repos de juguete (no llama a Claude)
```

Publica versiones con tags (`v0`, `v0.2`...). Los proyectos apuntan a un tag, así que un cambio en
capri solo les llega cuando mueves el tag o actualizan el suyo.
