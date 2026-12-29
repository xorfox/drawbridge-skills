import 'dotenv/config';
import { randomBytes } from 'node:crypto';
import cookieSession from 'cookie-session';
import express from 'express';
import * as oidc from 'openid-client';

const ISSUER = process.env['OIDC_ISSUER'] ?? '';
const CLIENT_ID = process.env['OIDC_CLIENT_ID'] ?? '';
const CLIENT_SECRET = process.env['OIDC_CLIENT_SECRET'] ?? '';
const APP_URL = (process.env['APP_URL'] ?? 'http://localhost:4200').replace(/\/+$/, '');
const SESSION_SECRET = process.env['SESSION_SECRET'] ?? randomBytes(32).toString('hex');
const redirectUri = `${APP_URL}/api/auth/callback`;

let oidcServer: oidc.Configuration | null = null;
async function getOidcServer(): Promise<oidc.Configuration> {
  if (oidcServer) return oidcServer;
  if (!ISSUER || !CLIENT_ID || !CLIENT_SECRET) {
    throw new Error('Missing OIDC_ISSUER, OIDC_CLIENT_ID, or OIDC_CLIENT_SECRET — see .env.example');
  }
  oidcServer = await oidc.discovery(new URL(ISSUER), CLIENT_ID, CLIENT_SECRET);
  return oidcServer;
}
