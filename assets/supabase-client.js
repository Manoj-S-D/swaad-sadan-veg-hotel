/* Supabase publishable key is safe for browser use; RLS protects every exposed table.
   Do not place a service-role/secret key in this file. */
window.SWAAD_SUPABASE_URL = 'https://rwobtvjbovznpiujarfk.supabase.co';
window.SWAAD_SUPABASE_KEY = 'sb_publishable_FoMJ_bxc6S9S3vl9RQ53XA_Iqjy3gi6';
window.swaadClient = window.supabase.createClient(window.SWAAD_SUPABASE_URL, window.SWAAD_SUPABASE_KEY);
