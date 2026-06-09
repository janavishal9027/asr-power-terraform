// Jenkins pipeline that mirrors what bitbucket-pipelines.yml used to do:
// preflight -> bootstrap host (idempotent) -> terraform apply.
//
// Runs on the built-in 'master' node because Jenkins is installed on the
// same VPS as LXD. All terraform/lxc commands here are local-exec; no SSH.
//
// Trigger model:
//   - 'develop' branch  -> automatic apply on push (CI deploy)
//   - any other branch  -> plan only, no apply (safety)
//   - manual button     -> 'Build with Parameters' — LXD_HOST,
//                          APPLICATION_NAME, CLUSTER_NAMES and DOMAIN have
//                          NO defaults and MUST be filled in (Preflight
//                          fails if blank).

pipeline {
  agent any

  parameters {
    string(name: 'LXD_HOST',         defaultValue: '',
           description: 'REQUIRED. LXD/VPS host address terraform-lxd connects to. Use 127.0.0.1 when Jenkins runs on the LXD host itself.')
    string(name: 'APPLICATION_NAME', defaultValue: '',
           description: 'REQUIRED. Logical app name; prefixes every container (e.g. asr-solar).')
    string(name: 'CLUSTER_NAMES',    defaultValue: '',
           description: 'REQUIRED. Comma-delimited cluster list (e.g. dev,prod). APPEND only — removing names triggers prevent_destroy.')
    string(name: 'DOMAIN',           defaultValue: '',
           description: 'REQUIRED. Public DNS apex (e.g. cntrlflix.com); per-cluster subdomain is <app>-<cluster>.<domain> (prod collapses to <app>.<domain>).')
    booleanParam(name: 'LE_STAGING', defaultValue: false,
           description: "Issue against Let's Encrypt staging (untrusted certs) while iterating.")
  }

  environment {
    // Surface the secret-text creds as environment variables. Jenkins masks
    // them automatically in log output.
    LXD_TRUST_PASSWORD = credentials('lxd-trust-password')
    LETSENCRYPT_EMAIL  = credentials('letsencrypt-email')

    // LXD_HOST is supplied as the LXD_HOST build parameter (see parameters{}),
    // not hard-coded here, so the LXD endpoint can be set per build.

    TF_IN_AUTOMATION   = 'true'
    TF_INPUT           = '0'
    TF_CLI_ARGS_apply  = '-auto-approve'
  }

  options {
    timestamps()
    timeout(time: 90, unit: 'MINUTES')
    disableConcurrentBuilds()    // serialize: terraform state is not concurrent-safe
  }

  stages {
    stage('Checkout') {
      steps {
        checkout scm
      }
    }

    stage('Preflight') {
      // Minimal checks that must pass before we even attempt bootstrap.
      // Terraform/lxc version checks moved to the post-bootstrap stage
      // because bootstrap-host.sh is what installs them.
      steps {
        // These params have NO defaults — fail fast with a clear message if
        // an operator launched the build without filling them in (or an
        // automatic trigger fired with them blank). Empty values would
        // otherwise surface as a confusing terraform validation error, or —
        // worse, for CLUSTER_NAMES — silently provision zero clusters.
        script {
          ['LXD_HOST', 'APPLICATION_NAME', 'CLUSTER_NAMES', 'DOMAIN'].each { p ->
            if (!params[p]?.trim()) {
              error("Parameter ${p} is required but was empty. Use 'Build with Parameters' and provide a value.")
            }
          }
        }
        sh '''
          set -euo pipefail
          echo "==> sudo without password works"
          sudo -n true
        '''
      }
    }

    stage('Bootstrap host (idempotent)') {
      steps {
        // Re-runs every build; each step in the script probes state and
        // skips work already done. Installs terraform + lxd if missing.
        sh '''
          set -euo pipefail
          sudo LXD_TRUST_PASSWORD="$LXD_TRUST_PASSWORD" \\
               bash scripts/bootstrap-host.sh
        '''
      }
    }

    stage('Verify tooling') {
      steps {
        sh '''
          set -euo pipefail
          echo "==> versions"
          terraform version
          sudo lxc version | head -5
          echo "==> snap bin on PATH under sudo"
          sudo bash -c 'command -v lxc'
        '''
      }
    }

    stage('Terraform init') {
      steps {
        dir('infra/terraform') {
          sh 'sudo -E terraform init -upgrade'
        }
      }
    }

    stage('Terraform plan') {
      steps {
        dir('infra/terraform') {
          sh """
            sudo -E terraform plan -out=tfplan \\
              -var lxd_host=${params.LXD_HOST} \\
              -var lxd_trust_password=\$LXD_TRUST_PASSWORD \\
              -var application_name=${params.APPLICATION_NAME} \\
              -var cluster_names=${params.CLUSTER_NAMES} \\
              -var domain=${params.DOMAIN} \\
              -var letsencrypt_email=\$LETSENCRYPT_EMAIL \\
              -var letsencrypt_staging=${params.LE_STAGING}
          """
        }
        archiveArtifacts artifacts: 'infra/terraform/tfplan', fingerprint: true
      }
    }

    stage('Terraform apply') {
      // Single-branch Pipeline job pointed at develop, so no branch guard
      // needed. Switch to a Multibranch Pipeline and re-add
      //   when { branch 'develop' }
      // if you ever want feature branches to plan-only.
      steps {
        dir('infra/terraform') {
          sh 'sudo -E terraform apply tfplan'
        }
      }
    }

    stage('Smoke') {
      steps {
        sh '''
          set -euo pipefail
          echo "==> Containers:"
          sudo lxc list
          echo "==> Per-cluster Postgres reachability:"
          for c in $(sudo lxc list -c n --format csv); do
            ip=$(sudo lxc list "$c" -c 4 --format csv | awk '{print $1}')
            [ -z "$ip" ] && continue
            (echo > /dev/tcp/"$ip"/5432) >/dev/null 2>&1 \\
              && echo "    OK   $c ($ip:5432)" \\
              || echo "    FAIL $c ($ip:5432)"
          done
        '''
      }
    }
  }

  post {
    always {
      // Clean up the plan artifact reference but keep terraform's own .terraform
      // dir cached on the agent (faster init next run). Wrapped in node{} so
      // this still runs when an early failure (e.g. missing credential in the
      // environment{} block) prevented the agent from being allocated.
      node('built-in') {
        sh 'rm -f infra/terraform/tfplan || true'
      }
    }
    failure {
      echo 'Pipeline failed. Inspect the stage logs above; terraform state is left intact for the next run to resume.'
    }
  }
}
