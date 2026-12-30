package com.airsim.phonecontrol;

/** Keeps SMS commands out of the Telecom call-ID path. */
final class AgentCommandDispatcher {
    interface Executor {
        Result execute(AgentCommand command);
    }

    record Result(boolean success, String error, int segments) {
        static Result success(int segments) { return new Result(true, "", segments); }
        static Result failure(String error) { return new Result(false, error, 0); }
    }

    private AgentCommandDispatcher() {}

    static Result execute(AgentCommand command, boolean callControlAvailable,
                          Executor telecom, Executor sms) {
        if (!command.isSupported()) return Result.failure("unsupported action");
        if ("send_sms".equals(command.action)) return sms.execute(command);
        if (!TelecomRolePolicy.canExecuteCallCommand(callControlAvailable, command.action)) {
            return Result.failure("通话控制不可用，请检查电话模式、后台授权和音频桥");
        }
        return telecom.execute(command);
    }
}
