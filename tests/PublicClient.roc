# Test build only. Preserve the method, headers and bytes on the request
# from rook-webhook. Only the three synthetic targets reach the listener.
import Env
import Host
import InternalHttp
import http.Request
import http.Response

PublicClient :: {}.{
	Error : [InvalidDestination, InvalidRequest, Timeout, Transport, ResponseTooLarge]

	new : () -> PublicClient
	new = || PublicClient.{}

	send! : PublicClient, Request => Try(Response, Error)
	send! = |_, request| {
		path = match request.uri() {
			"https://events.example/test" => "/test"
			"https://events.example/gone" => "/gone"
			"https://events.example/reject" => "/reject"
			_ => return Err(InvalidDestination)
		}
		port = Env.var_str!("TEST_RECEIVER_PORT") ? |_| Transport
		local = request.with_uri("http://127.0.0.1:${port}${path}")
		response = Host.http_send_request!(InternalHttp.to_host_request(local, 8000, 4096)) ? |_| Transport
		Ok(InternalHttp.from_host_response(response))
	}
}
