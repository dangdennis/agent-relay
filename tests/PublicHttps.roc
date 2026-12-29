# Only the smoke-test build uses this platform module. Forward signed requests
# for two synthetic destinations to the test listener on loopback.
import Env
import Http
import http.Header
import http.Request

PublicHttps :: [].{
	RequestData : { url : Str, headers : List({ name : Str, value : Str }), body : Str }
	Response : { status : U16, body : Str }
	Error : [InvalidDestination, InvalidRequest, Timeout, Transport, ResponseTooLarge]

	post_json! : RequestData => Try(Response, Error)
	post_json! = |input| {
		path = match input.url {
			"https://events.example/test" => "/test"
			"https://events.example/gone" => "/gone"
			"https://events.example/reject" => "/reject"
			_ => return Err(InvalidDestination)
		}
		port = Env.var_str!("TEST_RECEIVER_PORT") ? |_| Transport
		request = Request.from_method(POST)
			.with_uri("http://127.0.0.1:${port}${path}")
			.with_headers(input.headers.map(|{ name, value }| Header.{ name, value }))
			.with_body(input.body.to_utf8())
		response = Http.send!(request) ? |_| Transport
		Ok({ status: response.status(), body: Str.from_utf8_lossy(response.body()) })
	}
}
