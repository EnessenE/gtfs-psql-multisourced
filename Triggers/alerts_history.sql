-- Triggers: alert change history (log book) into public.alerts_history.
-- Requires Tables/alerts_history.sql and Functions/log_alerts_history.sql.

DROP TRIGGER IF EXISTS trg_alerts_history ON public.alerts;
CREATE TRIGGER trg_alerts_history
    AFTER INSERT OR UPDATE OR DELETE ON public.alerts
    FOR EACH ROW EXECUTE FUNCTION public.log_alerts_history();

DROP TRIGGER IF EXISTS trg_alert_active_periods_history ON public.alert_active_periods;
CREATE TRIGGER trg_alert_active_periods_history
    AFTER INSERT OR UPDATE OR DELETE ON public.alert_active_periods
    FOR EACH ROW EXECUTE FUNCTION public.log_alerts_history();
