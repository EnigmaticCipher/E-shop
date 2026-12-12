# Decision: Jenkins deploys to EKS directly (spike S2)

- Question: can Jenkins (LabRole through the instance profile) reach the EKS cluster?
- Result: yes. Build #5 ran update-kubeconfig, set image and rollout status for ui, and the rollout succeeded.
- How: terraform/ephemeral/access.tf creates an EKS access entry for the Jenkins role (type STANDARD)
  and attaches AmazonEKSClusterAdminPolicy at cluster scope.
- Why there is no conflict: Jenkins uses LabRole, while the worker nodes use LabEksClusterRole.
  EKS creates the node group's access entry by itself (API_AND_CONFIG_MAP mode), so the two never collide.
  The build report feared a clash because it assumed one role for both.
- Consequence: Plan B (ArgoCD) is not needed. Jenkins deploys with no static AWS keys.
- Limitation: cluster-admin is broad. Accepted for the lab, because LabRole cannot be narrowed.
- Tested on the ui service only.
