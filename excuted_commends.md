# 1. Connect kubectl to your EKS cluster
aws eks update-kubeconfig --name eks-shopops --region us-east-1

# 2. Create the gp3 StorageClass and monitoring namespace
kubectl apply -f k8s/storageclass-gp3.yaml
kubectl create namespace monitoring

# 3. Install the VictoriaMetrics Kubernetes Stack
helm upgrade --install vmks vm/victoria-metrics-k8s-stack \
  -n monitoring \
  -f k8s/monitoring-values.yaml

# 4. Wait for all monitoring pods (Operator, VMSingle, VMAgent, VMAlert, Grafana) to reach Running
kubectl get pods -n monitoring -w

# 5. Apply your CrashLoopBackOff VMRule
kubectl apply -f k8s/vmrule-crashloop.yaml


📸 Screenshot Milestone 1: Capture kubectl get pods -n monitoring and kubectl get pvc -n monitoring showing VMSingle and Grafana bound to gp3 volumes.


Step 7: Access Grafana, Export Dashboard JSON & Simulate CrashLoopBackOffOpen Grafana & VMAlert locally via port-forwarding:

# Forward Grafana (login: admin / shopops-admin)
kubectl port-forward -n monitoring svc/vmks-grafana 3000:80 &

# Forward VMAlert UI to view your alert rules
kubectl port-forward -n monitoring svc/vmalert-vmks-victoria-metrics-k8s-stack 8080:8080 &

Verify Datasource & Dashboards: Open http://localhost:3000. In Connections $\rightarrow$ Data sources, verify the pre-configured VictoriaMetrics (Prometheus-type) datasource passes Save & test. Open Dashboards—victoria-metrics-k8s-stack automatically provisions Kubernetes cluster, node, and pod dashboards. Open a Kubernetes compute/pod dashboard, capture a screenshot showing CPU/memory metrics for the retail namespace, and click Share $\rightarrow$ Export $\rightarrow$ Save to file to save the JSON in docs/evidence/.Simulate a CrashLoopBackOff Failure:

# Forward Grafana (login: admin / shopops-admin)
kubectl port-forward -n monitoring svc/vmks-grafana 3000:80 &

# Forward VMAlert UI to view your alert rules
kubectl port-forward -n monitoring svc/vmalert-vmks-victoria-metrics-k8s-stack 8080:8080 &

# Watch it enter CrashLoopBackOff
kubectl get pods -n retail -w
Wait ~2 minutes, then check http://localhost:8080 (VMAlert UI) to screenshot PodCrashLoopBackOff in the FIRING state. Afterwards, delete the test pod (kubectl delete pod crash-test -n retail).

# 1. Package your Python code into a zip file
zip -j incident_handler.zip lambda/incident_handler.py

# 2. Fetch your AWS Account ID and your team's existing SNS topic & S3 bucket names
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
TOPIC_ARN=$(aws sns list-topics --region us-east-1 --query 'Topics[?contains(TopicArn, `shopops`)].TopicArn | [0]' --output text)
BUCKET_NAME=$(aws s3api list-buckets --query 'Buckets[?contains(Name, `shopops`) && !contains(Name, `tfstate`)].Name | [0]' --output text)

# 3. Create the Lambda function using LabRole
aws lambda create-function \
  --function-name shopops-incident-handler \
  --runtime python3.12 \
  --role "arn:aws:iam::${ACCOUNT_ID}:role/LabRole" \
  --handler incident_handler.handler \
  --zip-file fileb://incident_handler.zip \
  --timeout 30 \
  --environment "Variables={CLUSTER=eks-shopops,NODEGROUP=shopops-workers,TABLE=shopops-incidents,BUCKET=${BUCKET_NAME}}" \
  --region us-east-1

# 4. Allow SNS to invoke the Lambda and subscribe it to your SNS topic
aws lambda add-permission \
  --function-name shopops-incident-handler \
  --statement-id AllowSNSInvoke \
  --action lambda:InvokeFunction \
  --principal sns.amazonaws.com \
  --source-arn "${TOPIC_ARN}" \
  --region us-east-1

aws sns subscribe \
  --topic-arn "${TOPIC_ARN}" \
  --protocol lambda \
  --notification-endpoint "arn:aws:lambda:us-east-1:${ACCOUNT_ID}:function:shopops-incident-handler" \
  --region us-east-1