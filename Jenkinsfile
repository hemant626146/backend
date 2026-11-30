pipeline {
    agent any

    options {
        disableConcurrentBuilds()
        buildDiscarder(logRotator(numToKeepStr: '10'))
        timestamps()
    }

    // Local Jenkins can't receive GitHub webhooks, so poll every ~2 minutes
    triggers { pollSCM('H/2 * * * *') }

    environment {
        IMAGE      = 'employee-backend'
        DEPLOY_DIR = '/opt/employee-app'
    }

    stages {
        stage('Test') {
            steps {
                sh '''
                  docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp \
                    -v "$WORKSPACE":/app -w /app node:22-alpine \
                    sh -c "npm install --no-audit --no-fund && npm test"
                '''
            }
        }

        stage('Build image') {
            steps {
                sh 'docker build -t $IMAGE:$BUILD_NUMBER -t $IMAGE:latest .'
            }
        }

        stage('Deploy') {
            steps {
                sh 'BACKEND_TAG=$BUILD_NUMBER docker compose -f $DEPLOY_DIR/docker-compose.yml up -d backend'
            }
        }

        stage('Health check') {
            steps {
                sh '''
                  for i in $(seq 1 20); do
                    curl -fsS http://localhost:3000/api/health && exit 0
                    sleep 3
                  done
                  echo "Backend did not become healthy"; docker logs --tail 50 backend; exit 1
                '''
            }
        }
    }

    post {
        always {
            sh 'rm -rf node_modules || true'
            sh 'docker image prune -f || true'
        }
    }
}
