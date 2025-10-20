function handler(event) {
    var request = event.request;
    request.headers['host'] = { value: '${alb_dns}' };
    return request;
}
