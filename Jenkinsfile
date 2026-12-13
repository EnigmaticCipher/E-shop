pipeline {
  agent any
  options { timeout(time: 40, unit: 'MINUTES'); disableConcurrentBuilds() }
  parameters {
    booleanParam(name: 'BUILD_ALL', defaultValue: false, description: 'Build every service')
  }
  environment {
    AWS_REGION = 'us-east-1'
    CLUSTER    = 'eks-shopops'
    SERVICES   = 'ui catalog cart orders checkout'
  }
  stages {
    stage('Detect changes') {
      steps {
        script {
          env.ACCOUNT = sh(script: 'aws sts get-caller-identity --query Account --output text', returnStdout: true).trim()
          env.REGISTRY = env.ACCOUNT + '.dkr.ecr.' + env.AWS_REGION + '.amazonaws.com'
          def changed = sh(script: 'for s in $SERVICES; do git diff --name-only HEAD~1 HEAD -- src/$s | grep -q . && printf "%s " $s; done; true', returnStdout: true).trim()
          env.CHANGED = params.BUILD_ALL ? env.SERVICES : changed
          echo 'Services to build: ' + env.CHANGED
        }
      }
    }
    stage('Build, scan, push') {
      when { expression { env.CHANGED?.trim() } }
      steps {
        sh '''
          aws ecr get-login-password --region $AWS_REGION | docker login --username AWS --password-stdin $REGISTRY
          for s in $CHANGED; do
            IMG=$REGISTRY/retail-$s:$BUILD_NUMBER
            docker build -t $IMG src/$s
            trivy image --severity CRITICAL --ignore-unfixed --exit-code 1 $IMG
            docker push $IMG
          done
        '''
      }
    }
    stage('Deploy and verify') {
      when { expression { env.CHANGED?.trim() } }
      steps {
          sh '''
          aws eks update-kubeconfig --name $CLUSTER --region $AWS_REGION
          kubectl get deploy -n retail
          for s in $CHANGED; do
            D=$s
            if [ "$s" = "cart" ]; then D=carts; fi
            kubectl set image deployment/$D "*=$REGISTRY/retail-$s:$BUILD_NUMBER" -n retail
            kubectl rollout status deployment/$D -n retail --timeout=180s || {
              kubectl get pods -n retail -o wide
              kubectl get events -n retail --sort-by=.lastTimestamp | tail -25
              kubectl logs deploy/$D -n retail --tail=40
              exit 1
            }
          done
        '''
      }
    }
  }
  post { always { cleanWs() } }
}
