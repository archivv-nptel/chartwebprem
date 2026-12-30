import { post } from './transport';

export interface Account {
  account_id: number;
}

export interface Page {
  account_id: number;
  after_id: number;
  limit: number;
}

export interface Change {
  account_id: number;
  id: number;
  expected_status: string;
  status: string;
  request_key: string;
}

export interface Entry {
  id: number;
  label: string;
  status: string;
}

export interface Results {
  items: Entry[];
  next_after_id: number;
}

export interface Updated {
  id: number;
  status: string;
}

export interface Grant {
  name: string;
  scopes: string[];
  expires_at: number;
}

export function list_campaigns(origin: string, key: string, data: Page): Promise<Results> {
  return post(origin, key, '/api/v2/chartwebprem/sdk/v1/list_campaigns', data);
}

export function list_conversations(origin: string, key: string, data: Page): Promise<Results> {
  return post(origin, key, '/api/v2/chartwebprem/sdk/v1/list_conversations', data);
}

export function change_status(origin: string, key: string, data: Change): Promise<Updated> {
  return post(origin, key, '/api/v2/chartwebprem/sdk/v1/change_status', data);
}

export function inspect_grant(origin: string, key: string, data: Account): Promise<Grant> {
  return post(origin, key, '/api/v2/chartwebprem/sdk/v1/inspect_grant', data);
}
