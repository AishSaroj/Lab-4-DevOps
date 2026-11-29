# Least privilege: the app may only READ its own DB secret. No list, no write, no other paths.
path "secret/data/lab4/db" {
  capabilities = ["read"]
}
