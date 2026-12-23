{ ... }:
{
  services.cloudflared = {
    enable = true;
    tunnels."dc7e294b-6324-4e10-96cd-bf8ba9fff71d" = {
      credentialsFile = "/var/lib/cloudflared/dc7e294b-6324-4e10-96cd-bf8ba9fff71d.json";
      default = "http_status:404";
      ingress = {
        "search.ajimenez.me" = {
          service = "https://localhost:443";
          originRequest = {
            originServerName = "search.ajimenez.me";
            noTLSVerify = true;
          };
        };
        "foto.ajimenez.me" = {
          service = "https://localhost:443";
          originRequest = {
            originServerName = "foto.ajimenez.me";
            noTLSVerify = true;
          };
        };
      };
    };
  };
}
