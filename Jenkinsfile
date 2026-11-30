// =============================================================================
//  BACKEND PIPELINE  (employee-api : Node.js + Express)
//
//  Flow (ACTION = deploy):
//    Checkout → Prepare → Install deps → [Unit tests | Dependency audit | Dockerfile lint]
//      → Build image → Image security scan → (Approval) → Rolling deploy (backend, backend-2) & Verify
//      → Promote to "latest" → Cleanup old images
//
//  Flow (ACTION = rollback):
//    Checkout → Prepare → Rollback to ROLLBACK_TAG → Verify → Promote
//
//  Concepts you can learn from this file are marked with  [CONCEPT]
// =============================================================================


// [CONCEPT] Helper functions – plain Groovy defined outside the pipeline{} block.
// They keep the stages short and let several stages reuse the same logic.

// The backend runs as TWO containers behind the nginx gateway (load balanced).
def backendInstances() { return ['backend', 'backend-2'] }

// Wait until Docker reports a container "healthy" (HEALTHCHECK in the Dockerfile).
def waitHealthy(String c) {
    sh """
      for i in \$(seq 1 30); do
        # "none" = image has no HEALTHCHECK (older builds) → rely on the curl checks
        status=\$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' ${c} 2>/dev/null || echo missing)
        echo "${c}: attempt \$i/30 – \$status"
        if [ "\$status" = healthy ] || [ "\$status" = none ]; then exit 0; fi
        sleep 3
      done
      docker logs --tail 50 ${c}; exit 1
    """
}

// [CONCEPT] Rolling update – replace ONE instance at a time and wait until it is
// healthy before touching the next. The gateway keeps sending traffic to the
// instance that is still up, so users see zero failed requests.
def deployBackend(String tag) {
    for (svc in backendInstances()) {
        echo "Rolling update: ${svc} → ${env.IMAGE}:${tag}"
        sh "BACKEND_TAG=${tag} ${env.COMPOSE} up -d ${svc}"
        waitHealthy(svc)
    }
}

// Verify every instance, then test the API directly AND through the gateway.
def verifyBackend() {
    for (svc in backendInstances()) { waitHealthy(svc) }
    sh '''
      echo "Direct check (127.0.0.1:3000 → backend):"
      curl -fsS --retry 10 --retry-delay 2 --retry-all-errors http://127.0.0.1:3000/api/health
      echo
      curl -fsS http://127.0.0.1:3000/api/employees > /dev/null && echo "GET /api/employees OK"

      if docker ps --format '{{.Names}}' | grep -qx gateway; then
        echo "Through the HTTPS gateway – X-Upstream shows which instance answered:"
        for i in 1 2 3 4; do
          curl -kfsS -o /dev/null -w '  %{http_code} via %header{x-upstream}\\n' https://127.0.0.1:9443/api/health
        done
      fi
    '''
}


pipeline {
    // [CONCEPT] agent – where the pipeline runs. "any" = the built-in Jenkins node.
    agent any

    // [CONCEPT] parameters – turn the job into "Build with Parameters".
    // Builds started automatically (pollSCM) use the default values.
    parameters {
        choice(name: 'ACTION', choices: ['deploy', 'rollback'],
               description: 'deploy = build & release current commit, rollback = re-deploy an old image')
        string(name: 'ROLLBACK_TAG', defaultValue: '',
               description: 'Only for rollback: image tag to go back to (see "docker images employee-backend")')
        booleanParam(name: 'SKIP_TESTS', defaultValue: false,
                     description: 'Skip unit tests / audit / lint (not recommended)')
        booleanParam(name: 'SECURITY_SCAN', defaultValue: true,
                     description: 'Scan the built image with Trivy')
        booleanParam(name: 'REQUIRE_APPROVAL', defaultValue: false,
                     description: 'Pause before deploy and wait for a human to click "Deploy"')
    }

    // [CONCEPT] options – job-wide behaviour.
    options {
        disableConcurrentBuilds()                        // never two deploys at once
        buildDiscarder(logRotator(numToKeepStr: '15'))   // keep last 15 builds
        timeout(time: 30, unit: 'MINUTES')               // kill hung builds
        timestamps()                                     // time on every log line
    }

    // [CONCEPT] triggers – local Jenkins can't receive GitHub webhooks,
    // so it polls GitHub every ~2 min and builds when there is a new commit.
    triggers { pollSCM('H/2 * * * *') }

    // [CONCEPT] environment – variables available to every stage (and to sh as $NAME).
    environment {
        IMAGE        = 'employee-backend'
        DEPLOY_DIR   = '/opt/employee-app'
        COMPOSE      = 'docker compose -f /opt/employee-app/docker-compose.yml'
        KEEP_IMAGES  = '5'                       // how many old build images to keep
        NODE_IMAGE   = 'node:22-alpine'
    }

    stages {

        // ---------------------------------------------------------------------
        stage('Prepare') {
            steps {
                // [CONCEPT] script{} – lets you write Groovy (variables, if, etc.)
                script {
                    // GIT_COMMIT is set automatically by the checkout step
                    env.GIT_SHORT = env.GIT_COMMIT.substring(0, 7)
                    // Tag = build number + commit → you can always tell what code is in an image
                    env.IMAGE_TAG = "${env.BUILD_NUMBER}-${env.GIT_SHORT}"

                    // [CONCEPT] currentBuild – change how the build looks in the Jenkins UI
                    currentBuild.displayName = params.ACTION == 'rollback'
                        ? "#${env.BUILD_NUMBER} rollback → ${params.ROLLBACK_TAG}"
                        : "#${env.BUILD_NUMBER} ${env.GIT_SHORT}"
                }
                sh '''
                  echo "Action      : $ACTION"
                  echo "Commit      : $GIT_COMMIT"
                  echo "Image tag   : $IMAGE_TAG"
                  echo "Running now : $(docker inspect -f '{{.Config.Image}}' backend 2>/dev/null || echo none), $(docker inspect -f '{{.Config.Image}}' backend-2 2>/dev/null || echo none)"
                  docker --version
                  docker compose version
                '''
            }
        }

        // ---------------------------------------------------------------------
        stage('Install dependencies') {
            // [CONCEPT] when – run a stage only if a condition is true
            when {
                allOf {
                    expression { params.ACTION == 'deploy' }
                    expression { !params.SKIP_TESTS }
                }
            }
            steps {
                // [CONCEPT] Run tools inside a throw-away container, so Jenkins
                // doesn't need Node installed. -u keeps files owned by jenkins.
                sh '''
                  docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp \
                    -v "$WORKSPACE":/app -w /app $NODE_IMAGE \
                    npm install --no-fund
                '''
            }
        }

        // ---------------------------------------------------------------------
        // [CONCEPT] parallel – independent checks run at the same time (faster build)
        stage('Quality checks') {
            when {
                allOf {
                    expression { params.ACTION == 'deploy' }
                    expression { !params.SKIP_TESTS }
                }
            }
            parallel {
                stage('Unit tests') {
                    steps {
                        // spec reporter → readable console log
                        // junit reporter → XML file that Jenkins turns into a "Test Result" page
                        sh '''
                          docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp \
                            -v "$WORKSPACE":/app -w /app $NODE_IMAGE \
                            node --test \
                              --test-reporter=spec  --test-reporter-destination=stdout \
                              --test-reporter=junit --test-reporter-destination=test-results.xml
                        '''
                    }
                    post {
                        // [CONCEPT] junit – publish test results (trend graph on the job page)
                        always { junit allowEmptyResults: true, testResults: 'test-results.xml' }
                    }
                }

                stage('Dependency audit') {
                    steps {
                        // [CONCEPT] catchError – a failing check marks the STAGE yellow (UNSTABLE)
                        // but does not stop the pipeline. Use for "warn, don't block" checks.
                        catchError(buildResult: 'SUCCESS', stageResult: 'UNSTABLE') {
                            // save output to a file (archived later), print it, keep the real exit code
                            sh '''
                              set +e
                              docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp \
                                -v "$WORKSPACE":/app -w /app $NODE_IMAGE \
                                npm audit --audit-level=high > npm-audit.txt 2>&1
                              rc=$?
                              cat npm-audit.txt
                              exit $rc
                            '''
                        }
                    }
                }

                stage('Dockerfile lint') {
                    steps {
                        // hadolint checks Dockerfile best practices; only "error" level fails
                        sh 'docker run --rm -i hadolint/hadolint hadolint --failure-threshold error - < Dockerfile'
                    }
                }
            }
        }

        // ---------------------------------------------------------------------
        stage('Build image') {
            when { expression { params.ACTION == 'deploy' } }
            steps {
                // [CONCEPT] Image labels – metadata stored inside the image.
                // Later: docker inspect employee-backend:<tag> shows which commit/build made it.
                sh '''
                  docker build \
                    --label org.opencontainers.image.revision=$GIT_COMMIT \
                    --label org.opencontainers.image.source=$GIT_URL \
                    --label jenkins.build.number=$BUILD_NUMBER \
                    --label jenkins.build.url=$BUILD_URL \
                    -t $IMAGE:$IMAGE_TAG .
                  docker image ls $IMAGE
                '''
                // NOTE: we do NOT tag "latest" yet. "latest" = last version that passed
                // health checks, so it is always safe to roll back to.
            }
        }

        // ---------------------------------------------------------------------
        stage('Image security scan') {
            when {
                allOf {
                    expression { params.ACTION == 'deploy' }
                    expression { params.SECURITY_SCAN }
                }
            }
            steps {
                // Trivy scans OS packages + npm packages inside the image for known CVEs.
                // The trivy-cache volume keeps its database so later scans are fast.
                catchError(buildResult: 'SUCCESS', stageResult: 'UNSTABLE') {
                    sh '''
                      set +e
                      docker run --rm \
                        -v /var/run/docker.sock:/var/run/docker.sock \
                        -v trivy-cache:/root/.cache/ \
                        aquasec/trivy:latest image --quiet --scanners vuln \
                        --severity HIGH,CRITICAL --ignore-unfixed \
                        --exit-code 1 $IMAGE:$IMAGE_TAG > trivy-report.txt 2>&1
                      rc=$?
                      cat trivy-report.txt
                      exit $rc
                    '''
                }
            }
        }

        // ---------------------------------------------------------------------
        stage('Approval') {
            when {
                allOf {
                    expression { params.ACTION == 'deploy' }
                    expression { params.REQUIRE_APPROVAL }
                }
            }
            steps {
                // [CONCEPT] input – the build pauses; someone clicks Deploy/Abort in the UI.
                // timeout → auto-abort if nobody answers.
                timeout(time: 15, unit: 'MINUTES') {
                    input message: "Deploy ${env.IMAGE}:${env.IMAGE_TAG}?", ok: 'Deploy'
                }
            }
        }

        // ---------------------------------------------------------------------
        stage('Deploy & Verify') {
            when { expression { params.ACTION == 'deploy' } }
            steps {
                script {
                    deployBackend(env.IMAGE_TAG)
                    verifyBackend()
                }
            }
            post {
                // [CONCEPT] Automatic rollback – stage-level post{} runs only for this stage.
                // If the new version is unhealthy, put "latest" (last good) back.
                failure {
                    echo "New version failed – rolling back to ${env.IMAGE}:latest"
                    script {
                        deployBackend('latest')
                        verifyBackend()
                    }
                }
            }
        }

        // ---------------------------------------------------------------------
        stage('Rollback') {
            when { expression { params.ACTION == 'rollback' } }
            steps {
                script {
                    if (!params.ROLLBACK_TAG?.trim()) {
                        error 'ROLLBACK_TAG is empty – choose a tag from "docker images employee-backend"'
                    }
                    // Fail early with a clear message if the tag doesn't exist
                    sh "docker image inspect ${env.IMAGE}:${params.ROLLBACK_TAG} > /dev/null"
                    env.IMAGE_TAG = params.ROLLBACK_TAG
                    deployBackend(env.IMAGE_TAG)
                    verifyBackend()
                }
            }
        }

        // ---------------------------------------------------------------------
        stage('Promote to latest') {
            steps {
                // Only reached when the deployed version is healthy
                sh 'docker tag $IMAGE:$IMAGE_TAG $IMAGE:latest'
                echo "${env.IMAGE}:latest now points to ${env.IMAGE_TAG}"
            }
        }

        // ---------------------------------------------------------------------
        stage('Cleanup old images') {
            steps {
                // Keep the newest $KEEP_IMAGES build tags (for rollback), delete the rest.
                // Tags look like "12-a1b2c3d" – sort numerically on the build number.
                sh '''
                  docker images $IMAGE --format '{{.Tag}}' \
                    | grep -E '^[0-9]+' | sort -t- -k1,1 -n -r \
                    | tail -n +$((KEEP_IMAGES + 1)) \
                    | xargs -r -I{} docker rmi $IMAGE:{} || true
                  docker image prune -f
                  echo "Images kept:"; docker images $IMAGE
                '''
            }
        }
    }

    // [CONCEPT] post – runs after all stages, depending on the final result
    post {
        always {
            // [CONCEPT] archiveArtifacts – files saved with the build (download from build page)
            archiveArtifacts artifacts: 'test-results.xml, npm-audit.txt, trivy-report.txt',
                             allowEmptyArchive: true
            script {
                currentBuild.description = "image: ${env.IMAGE}:${env.IMAGE_TAG ?: '-'}"
            }
        }
        success  { echo "✅ Backend ${env.IMAGE_TAG} is live – https://localhost:9443/api/health" }
        unstable { echo "⚠️  Deployed, but some checks reported warnings – see yellow stages" }
        failure  { echo "❌ Pipeline failed – see the red stage above" }
        // [CONCEPT] cleanWs – delete the workspace so the next build starts clean
        cleanup  { cleanWs() }
    }
}
