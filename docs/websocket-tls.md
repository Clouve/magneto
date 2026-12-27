# The AI Assistant's terminal stays blank on a local cluster (untrusted certificate)

The Magneto Agent's web terminal (ttyd) runs over a WebSocket (`wss://`). A browser silently refuses a WebSocket to a host
whose TLS certificate it doesn't trust, even after someone accepted the certificate warning: the page and its HTTP requests
work, but `new WebSocket("wss://...")` fails before a request leaves the browser.

Symptoms: the terminal's iframe loads but stays blank, the AI client never starts (or seems to start and exit), and the
server's log shows repeated `/_clv/chat/token` fetches and no `/_clv/chat/*/ws` entry. It affects every deployment with
`x-clouve-agent: enabled: true`, AI Studio's included. Plain Docker runs are unaffected (HTTP only).

## Cause

A local cluster set up with strato's `selfsigned` certificate issuer strategy has a `gcp-prod` ClusterIssuer with
`spec.selfSigned: {}`. Each tenant ingress then gets its own self-signed certificate with no shared CA, so trusting one in the
operating system doesn't help.

```bash
# An empty issuer, or one equal to the subject, means a self-signed certificate
kubectl get secret <tls-secret> -n <ns> -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -issuer -subject
# The issuer itself
kubectl get clusterissuer gcp-prod -o yaml | grep -A1 'spec:'
```

## Fix

Pick the `dev` strategy, the first choice, when strato asks. It asks for `setup`, `setup-load-balancer` and
`setup-cert-issuers` on a local cluster (`strato/cluster/action`, `CERT_ISSUER_STRATEGY_ARR`). From the workspace root:

```bash
./strato/cluster/action clv create               # create the kind cluster
./strato/cluster/action clv setup                # pick "dev" at the strategy prompt
./strato/cluster/action clv setup-cert-issuers   # or, on an existing cluster: pick "dev"
```

`dev` makes `gcp-prod` a real public ACME issuer (Google Trust Services), as on the real clusters. It solves DNS-01 for the
`clouve.app` and `clouve.ai` zones, so the cluster needs valid GCP credentials for the project `clouve-develop`, and HTTP-01
for other domains. Its certificates chain to a root that every browser trusts. The manifest is
`strato/cluster/k8s/manifests/clouve-e2e/cert-issuers/dev/gcp-ca.yaml`.
