# Clínica API — Backend

API REST SaaS multitenant para gestión de clínicas. Construida con **Rails 7.2 en modo API**.

---

## Stack

| Capa | Tecnología |
|------|-----------|
| Framework | Rails 7.2 (API mode) |
| Base de datos | PostgreSQL |
| Servidor | Puma |
| Auth | Devise (contraseñas) + JWT propio (`AccessToken`) en cookies httpOnly o `Authorization: Bearer` |
| Multitenancy | acts_as_tenant (por `organization_id`) |
| Autorización | Pundit (policies por recurso) |
| Jobs | Solid Queue |
| Archivos | ActiveStorage: disco local en dev, **Supabase Storage** (protocolo S3, bucket privado) en prod |
| Paginación | Pagy (~9.0) |
| CORS | rack-cors |
| Rate limiting | rack-attack |
| Docs API | rswag (Swagger UI en `/api-docs`) |

---

## Arquitectura multitenant

Cada organización (clínica) es un tenant aislado. El tenant se resuelve por el header `X-Organization-Slug` en cada request.

```
ApplicationController
  before_action :authenticate_user!   # valida JWT + org
  before_action :set_tenant           # ActsAsTenant.current_tenant = org
```

Todos los modelos principales declaran `acts_as_tenant :organization`, lo que scopa automáticamente todas las queries al tenant activo.

---

## Modelos principales

| Modelo | Descripción |
|--------|-------------|
| `Organization` | Clínica/tenant. Tiene plan, trial, features, logo (ActiveStorage) |
| `User` | Usuario del sistema. Roles: `admin`, `doctor`, `receptionist`, `patient`, `superadmin` |
| `Doctor` | Perfil médico ligado a un User. Tiene specialty, schedules, schedule_blocks |
| `Schedule` | Horario semanal del doctor (day_of_week, start_time, end_time) |
| `ScheduleBlock` | Bloqueos de agenda del doctor (vacaciones, etc.) |
| `Patient` | Paciente. Tiene weight_records |
| `Owner` | Dueño del paciente (veterinaria/pediatría) |
| `Appointment` | Cita médica. Estados: pending → confirmed → in_progress → completed / cancelled / no_show |
| `MedicalRecord` | Expediente clínico ligado a una cita |
| `Notification` | Notificación de sistema ligada a una cita y un usuario |
| `WaitlistEntry` | Entrada en la lista de espera |
| `PlanConfiguration` | Features habilitadas por plan (configurable por superadmin) |
| `JwtDenylist` | Tokens JWT revocados (logout) |
| `RefreshToken` | Tokens de refresh para renovación silenciosa |

---

## Planes y features

Los features se almacenan en `PlanConfiguration` y se consultan con `organization.enabled_features`.

| Feature | Trial | Basic | Professional | Enterprise |
|---------|:-----:|:-----:|:------------:|:----------:|
| `appointments` | ✅ | ✅ | ✅ | ✅ |
| `medical_records` | ✅ | ✅ | ✅ | ✅ |
| `notifications` | ✅ | ✅ | ✅ | ✅ |
| `reports` | ❌ | ✅ | ✅ | ✅ |
| `multi_doctor` | ❌ | ❌ | ✅ | ✅ |
| `whatsapp_notifications` | ❌ | ❌ | ✅ | ✅ |
| `inventory` | ❌ | ❌ | ❌ | ✅ |
| `custom_branding` | ❌ | ❌ | ❌ | ✅ |

El límite de doctores se valida en el modelo `Doctor` (validación `on: :create`): sin `multi_doctor` solo se permite 1 doctor activo.

---

## Rutas principales (`/api/v1/`)

```
POST   auth/sign_up              # Registro de nueva org + admin
POST   auth/sign_in              # Login
DELETE auth/sign_out             # Logout
POST   auth/refresh              # Refresh de token
POST   auth/sign_up_staff        # Crear usuario staff (admin)
POST   auth/forgot_password
POST   auth/reset_password

GET    lookup?email=             # Público: resuelve org slug por email (login step 1)

GET    me                        # Perfil del usuario actual (incluye org + logo_url)
PATCH  me                        # Actualizar perfil
PATCH  me/change_password

GET/PATCH/DELETE  organization              # Datos de la org
PATCH             organization/upload_logo  # Subir logo (ActiveStorage)

resources :users               # CRUD de usuarios (solo admin via Pundit)
resources :doctors             # Con: schedules, schedule_blocks, availability, weekly_appointments
resources :patients            # Con: weight_records, medical_records
resources :owners              # Con: patients anidados
resources :appointments        # Con: confirm, cancel, complete, start, no_show, cancel_series
resources :medical_records
resources :notifications       # Con: mark_as_read, mark_all_as_read
resources :waitlist_entries

GET    dashboard/stats          # KPIs del dashboard
GET    dashboard/reports        # Reportes (requiere feature "reports")
GET    search                   # Búsqueda global
```

GET    announcements            # Avisos vigentes del equipo Agendia para la clínica
```

### Backoffice (`/api/superadmin/`)

Usado por el portal en `/backoffice`. Sesión propia (cookies `agendia_sa_*`, 15 min / máx. 12 h), **MFA TOTP obligatorio** y roles internos (`owner`, `support`, `sales`, `finance`). Toda escritura queda en `AuditLog`.

```
POST   auth/sign_in | auth/mfa | auth/refresh | auth/step_up    DELETE auth/sign_out
GET    me    GET mfa   POST mfa/setup | mfa/enable | mfa/backup_codes

GET    overview | platform | collections | tasks | audit_logs
POST   platform/jobs/:id/retry          DELETE platform/jobs/:id
resources :customers (index, show) + notes        # Ficha 360° de cada clínica
resources :organizations (index, show, create, update)
  PATCH  :id/update_license                       # Plan, estado, precio, inicio de cobro
  PATCH  :id/update_features                      # Funciones por cliente (excepciones al plan)
  POST   :id/impersonate                          # Entrar como cliente (motivo + MFA reciente)
  POST   :id/export_backup                        # Datos clínicos (sólo owner, motivo + MFA reciente)
resources :support_users (index, show, update)    # Soporte de usuarios de todas las clínicas
  POST   :id/resend_verification | verify_email | send_password_reset | unlock | sign_out_all
resources :announcements (index, create, update, destroy)
resources :email_logs (index)                     # Historial de correos enviados
GET    exports/:kind                              # CSV: customers, payments, users, audit_logs, email_logs
resources :users                                  # Equipo Agendia (+ change_password, reset_mfa)
resources :plan_configurations, :billing, :salespersons (+ payments)
GET    reports/commissions
```

---

## Seguridad

- **Sesión con cookies httpOnly** (`X-Auth-Mode: cookie`) + verificación de `Origin` en escrituras (CSRF). Los clientes con `Authorization: Bearer` siguen funcionando.
- **Access tokens** (`app/services/access_token.rb`): JWT HS256 con `sub`, `org`, `jti`, `iat`, `exp`. Revocables por `jti` (`JwtDenylist`) o todos a la vez con `User#revoke_all_sessions!` (marca `users.sessions_revoked_at`; los tokens con `iat` anterior dejan de valer al instante). Se usa al cerrar sesiones desde soporte, desactivar usuarios, cambiar contraseñas por terceros, reiniciar MFA y al detectar reuso de refresh token.
- **Refresh tokens** rotativos con detección de reuso (`RefreshToken`).
- **Rate limiting** con rack-attack (`config/initializers/rack_attack.rb`). El bloqueo de login por correo se consulta/reinicia con `LoginThrottle`.
- **Funciones por plan** aplicadas en la API (`Organization#feature?` / `enabled_features`), más **excepciones por cliente** en `organizations.feature_overrides` (`{ "inventory" => { "enabled" => true, "until" => "2027-01-31" } }`); al vencer vuelven al plan. Las funciones base (`PlanConfiguration::ALWAYS_ON`) nunca se quitan.
- **Auditoría** (`AuditLog`, inmutable): cada escritura del backoffice guarda `metadata.summary` con un resumen legible del cambio (`audit_summary!` en el controlador).
- **Historial de correos** (`EmailLog`): `ApplicationMailer` registra cada envío (enviado / falló con error).

---

## Archivos (Supabase Storage)

En producción los archivos van a Supabase Storage (servicio `supabase` en `config/storage.yml`, protocolo S3, **bucket privado**; el navegador los recibe con URLs firmadas de corta duración vía `rails_blob_url`). El disco de Render se borra en cada deploy: **sin `STORAGE_*` configurado, producción rechaza las subidas** (`PersistentStorage`, 503 `storage_unavailable`).

Rutas en el bucket (`app/services/storage_keys.rb`), sólo con ids y nombre aleatorio (el nombre original vive en la base):

```
<org_id>/logo/<token>
<org_id>/pacientes/<patient_id>/expedientes/<medical_record_id>/<token>
```

Al subir archivos nuevos usar siempre `StorageKeys` (p. ej. `attach(StorageKeys.upload(file, StorageKeys.logo(org)))`).

Validar las llaves: `bin/rails storage:check` (sube, lee, prueba la URL firmada, confirma que el bucket es privado y borra). En el backoffice, Plataforma → "Archivos" hace una prueba de escritura real.

---

## Jobs (Solid Queue)

| Job | Trigger | Descripción |
|-----|---------|-------------|
| `AppointmentConfirmationJob` | `after_create_commit` + status → confirmed | Envía confirmación |
| `AppointmentCancellationJob` | status → cancelled | Envía aviso de cancelación |
| `AppointmentReminderJob` | Schedulado | Recordatorios antes de la cita |
| `WaitlistNotificationJob` | Cita cancelada | Notifica a pacientes en espera |

---

## Autorización (Pundit)

Cada recurso tiene su policy en `app/policies/`. Roles definidos en `ApplicationPolicy`:

| Acción | Admin | Doctor | Recepcionista |
|--------|:-----:|:------:|:-------------:|
| Ver citas / doctores / pacientes | ✅ | ✅ | ✅ |
| Crear/cancelar/confirmar citas | ✅ | ✅ | ✅ |
| Crear/editar expedientes | ✅ | ✅ | ❌ |
| Crear pacientes / dueños | ✅ | ✅ (ver) | ✅ |
| Gestionar doctores | ✅ | ❌ | ❌ |
| Gestionar usuarios | ✅ | ❌ | ❌ |
| Configurar organización | ✅ | ❌ | ❌ |

---

## Convenciones importantes

- **Todo SQL raw** en `.order()`, `.group()`, `.pluck()` debe envolverse en `Arel.sql()` (Rails 7.2 strict mode).
- **`ActsAsTenant.without_tenant { ... }`** para queries cross-tenant (ej. lookup por email en login, PlanConfiguration).
- El email de la organización es **inmutable** — no está en `organization_params` del controller.
- `rails_blob_url(org.logo_file, host: request.base_url)` para generar URLs de ActiveStorage.
- La ruta catch-all `match '*unmatched'` excluye `/rails/` para no interceptar rutas de ActiveStorage.
- Usar `reorder()` en lugar de `order()` cuando se quiere sobreescribir el orden de un scope previo.

---

## Variables de entorno

```env
DATABASE_URL=postgresql://...
RAILS_MASTER_KEY=...
FRONTEND_URL=https://agendia.sysco.com.gt      # CORS y orígenes de confianza
RESEND_API_KEY=...                             # o SMTP_HOST / SMTP_* para correo
MAILER_FROM=...

# Archivos (Supabase Storage, protocolo S3)
STORAGE_ENDPOINT=https://<proyecto>.storage.supabase.co/storage/v1/s3
STORAGE_REGION=us-east-2
STORAGE_BUCKET=agendia-files
STORAGE_ACCESS_KEY_ID=...
STORAGE_SECRET_ACCESS_KEY=...

SUPERADMIN_ALLOWED_IPS=                        # opcional: lista de IPs/rangos para el backoffice
```

---

## Comandos

```bash
bundle install
rails db:create db:migrate db:seed
rails s -p 3010          # http://localhost:3010
bin/jobs                 # Worker de Solid Queue
bundle exec rspec        # Tests
bin/rails storage:check  # Probar el almacenamiento de Supabase
```

---

## Despliegue

- **Render despliega la API desde `main`**; Vercel despliega el portal desde `main`. El trabajo se hace en ramas `feature/*` → `development` → `main`.
- Publicar **primero la API** y esperar a que esté viva antes de publicar el portal.
- Al arrancar, el contenedor corre `bin/rails db:prepare` (las migraciones se aplican solas).
