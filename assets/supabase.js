const SUPABASE_URL="https://rwobtvjbovznpiujarfk.supabase.co";
const SUPABASE_PUBLISHABLE_KEY="sb_publishable_FoMJ_bxc6S9S3vl9RQ53XA_Iqjy3gi6";
// Keep each tab's authentication independent so simultaneous customer/staff
// workspaces never overwrite one another's credentials.
window.swaadSupabase=window.supabase.createClient(SUPABASE_URL,SUPABASE_PUBLISHABLE_KEY,{auth:{storage:window.sessionStorage,storageKey:'swaad-auth',persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}});

