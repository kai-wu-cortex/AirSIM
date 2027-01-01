import { isIP } from 'node:net';
import { writeFileSync, renameSync, realpathSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

// Shared HTTPS installations can include these without replacing ACME or WSS routes.
export const wakeHTTP = `
  map $uri $airsim_wake_enrollment {
    default "";
    /v1/wake/enroll $binary_remote_addr;
  }
  limit_req_zone $airsim_wake_enrollment zone=airsim_wake_enroll:1m rate=30r/m;
  limit_req_zone $binary_remote_addr zone=airsim_wake_requests:1m rate=30r/s;
  limit_conn_zone $binary_remote_addr zone=airsim_wake_connections:1m;`;

export const wakeLocation = `
    location ~ ^/v1/wake/(healthz|enroll|revoke|deliver)$ {
      access_log off;
      limit_req zone=airsim_wake_enroll burst=20 nodelay;
      limit_req zone=airsim_wake_requests burst=90 nodelay;
      limit_req_status 429;
      limit_conn airsim_wake_connections 64;
      limit_conn_status 429;
      client_max_body_size 16k;
      client_body_buffer_size 16k;
      client_body_timeout 10s;
      proxy_pass http://127.0.0.1:8792;
      proxy_http_version 1.1;
      proxy_set_header Host $host;
      proxy_set_header Connection "";
      proxy_set_header X-Forwarded-Proto https;
      proxy_buffering off;
      proxy_request_buffering off;
      proxy_next_upstream off;
      proxy_connect_timeout 2s;
      proxy_read_timeout 30s;
    }`;

// Operator-only opt-in. A private QR Relay never hosts the Apple provider.
export function nginxIPConfig(ip, tls = false, wake = false) {
  if (isIP(ip) !== 4) throw new Error('A public IPv4 literal is required');
  if (wake && !tls) throw new Error('--wake requires --tls');
  return `user nginx;
worker_processes auto;
pid /run/airsim-relay-https/nginx.pid;
error_log stderr crit;
events { worker_connections 4096; }
http {${wake ? wakeHTTP : ''}
  access_log off;
  server_tokens off;
  client_max_body_size 5m;
  client_body_temp_path /var/cache/airsim-relay-https/client_temp;
  proxy_temp_path /var/cache/airsim-relay-https/proxy_temp;
  fastcgi_temp_path /var/cache/airsim-relay-https/fastcgi_temp;
  uwsgi_temp_path /var/cache/airsim-relay-https/uwsgi_temp;
  scgi_temp_path /var/cache/airsim-relay-https/scgi_temp;
  map $http_upgrade $airsim_connection_upgrade { default upgrade; '' close; }
  server {
    listen 80 default_server;
    server_name ${ip};
    location ^~ /.well-known/acme-challenge/ {
      root /var/lib/airsim-acme-webroot;
      default_type text/plain;
      try_files $uri =404;
    }
    # Do not expose authenticated APIs over plaintext, even via redirects.
    location / { return 404; }
  }
  ${tls ? `server {
    listen 443 ssl default_server;
    server_name ${ip};
    ssl_certificate /etc/airsim-relay/letsencrypt/live/airsim-relay-ip/fullchain.pem;
    ssl_certificate_key /etc/airsim-relay/letsencrypt/live/airsim-relay-ip/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_session_cache shared:AirSIMSSL:10m;
    ssl_session_timeout 1d;${wake ? wakeLocation : ''}
    location / {
      proxy_pass http://127.0.0.1:8787;
      proxy_http_version 1.1;
      # A fixed Host prevents client-controlled Host from changing generated media URLs.
      proxy_set_header Host ${ip};
      proxy_set_header X-Forwarded-Proto https;
      proxy_set_header Upgrade $http_upgrade;
      proxy_set_header Connection $airsim_connection_upgrade;
      proxy_buffering off;
      proxy_read_timeout 6h;
      proxy_send_timeout 6h;
    }
  }` : ''}
}
`;
}

if (process.argv[1] && import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href) {
  const [ip, output, ...flags] = process.argv.slice(2);
  if (!output || flags.some(flag => !['--tls', '--wake'].includes(flag)))
    throw new Error('Usage: configure-ip.mjs IPv4 OUTPUT [--tls [--wake]]');
  const temporary = output + '.new';
  writeFileSync(temporary, nginxIPConfig(ip, flags.includes('--tls'), flags.includes('--wake')), { mode: 0o640 });
  renameSync(temporary, output);
}
