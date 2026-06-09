# ---------------------------------------------------------------------------
# LXD host + provider connection
# ---------------------------------------------------------------------------

variable "lxd_host" {
  description = "LXD server IP address (use 127.0.0.1 when terraform is invoked on the host itself)."
  type        = string
}

variable "lxd_trust_password" {
  description = "LXD trust password (set via core.trust_password by the bootstrap script)."
  type        = string
  sensitive   = true
}

# ---------------------------------------------------------------------------
# Public DNS
# ---------------------------------------------------------------------------

variable "domain" {
  description = "Public DNS apex for all environment subdomains (e.g. 'cntrlflix.com'). No default so a missing value fails loud rather than silently using a stale domain."
  type        = string

  validation {
    condition     = !startswith(var.domain, ".") && !endswith(var.domain, ".") && length(var.domain) > 0
    error_message = "domain must be a bare apex like 'example.com' (no leading/trailing dot)."
  }
}

variable "letsencrypt_email" {
  description = "Contact email for Let's Encrypt account + expiry warnings."
  type        = string

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.letsencrypt_email))
    error_message = "letsencrypt_email must look like a valid email address."
  }
}

variable "letsencrypt_staging" {
  description = "Use Let's Encrypt staging CA (untrusted certs but no rate limits). Flip to true while iterating, false for real certs."
  type        = bool
  default     = false
}

# ---------------------------------------------------------------------------
# Per-cluster topology
#
# An "application" is a logical product (here, "asr-solar"). Each application
# can have N clusters; ASR Solar uses exactly two: dev and prod. One LXD
# container per cluster runs k3s hosting the FastAPI backend (asr-solar-be)
# and the React SPA (asr-solar-fe), plus a plain in-container PostgreSQL
# (schema "spm") they depend on. No Kafka, no pgvector, no AI services.
#
# Container names are `<application_name>-<cluster_name>`, e.g. asr-solar-dev.
# Public subdomain is the single per-cluster host `<application_name>-<cluster_name>.<domain>`
# (prod collapses to the apex `<application_name>.<domain>`), e.g.
# asr-solar-dev.cntrlflix.com / asr-solar.cntrlflix.com. Traefik routes /api
# to the backend and / to the SPA under that one host.
# ---------------------------------------------------------------------------

variable "application_name" {
  description = "Logical application/product name (e.g. 'asr-solar'). Used as the prefix for every container name and as a label propagated into k3s metadata."
  type        = string
  default     = "asr-solar"

  validation {
    # Must satisfy LXD instance-name rules AND leave headroom for
    # `<application_name>-<cluster_name>` to stay under LXD's 63-char limit.
    # Cap the application name itself at 20 chars so even the longest
    # plausible cluster name still fits.
    condition     = can(regex("^[a-z0-9][a-z0-9-]{0,19}$", var.application_name))
    error_message = "application_name must be lowercase alphanumeric with hyphens, 1-20 chars, no leading hyphen."
  }
}

variable "cluster_names" {
  description = "Comma-delimited list of cluster names. ASR Solar uses exactly two: 'dev,prod'. Each entry produces an LXD container '<application_name>-<cluster_name>'. Stored as a string so a CI repo variable (which only holds strings) can drive it directly. APPEND new clusters at the END of the list — inserting in the middle renumbers the auto-assigned bridge IPs of every later cluster, which prevent_destroy will then refuse."
  type        = string
  default     = "dev,prod"

  validation {
    # Every trimmed entry must satisfy LXD instance-name rules. Empty
    # entries (trailing comma, double comma) are tolerated by the split
    # logic in main.tf, but anything non-empty must be a valid name.
    condition = alltrue([
      for n in [for s in split(",", var.cluster_names) : trimspace(s) if trimspace(s) != ""] :
      can(regex("^[a-z0-9][a-z0-9-]{0,40}$", n))
    ])
    error_message = "Each cluster name (between commas) must be lowercase alphanumeric with hyphens, 1-40 chars, no leading hyphen."
  }
}

variable "bridge_cidr" {
  description = "lxdbr0 subnet — must match BRIDGE_CIDR in the bootstrap script. Terraform doesn't carve IPs out of this range itself; lxdbr0's built-in DHCP server assigns each container a free address from this subnet automatically. The variable is kept here so the bootstrap-host.sh side can still see it via the pipeline."
  type        = string
  default     = "10.86.216.0/24"

  validation {
    condition     = can(cidrnetmask(var.bridge_cidr))
    error_message = "bridge_cidr must be a valid IPv4 CIDR (e.g. '10.86.216.0/24')."
  }
}

# ---------------------------------------------------------------------------
# Application secrets are intentionally OUT OF SCOPE here.
#
# This Terraform provisions infrastructure only (LXD container, k3s, Postgres,
# namespace, ingress ConfigMap). The ASR Solar backend's secrets — JWT signing
# key (JWT_SECRET), the DB password the app connects with, CORS origins, etc.
# (see asr-solar-be app/core/config.py) — are created by the app-deploy
# pipeline (Helm/manifest values → K8s Secrets) at deploy time, not here.
#
# The in-container Postgres superuser password is set by cluster-bootstrap.sh
# to the cluster name (dev/prod); the deploy pipeline points the backend's
# DATABASE_URL at <container-ip>:5432/asr_solar with search_path=spm.
# ---------------------------------------------------------------------------
