const express = require('express');
const winston = require('winston');
require('dotenv').config();

const logger = winston.createLogger({
  level: process.env.LOG_LEVEL || 'info',
  format: winston.format.combine(
    winston.format.timestamp(),
    winston.format.json()
  ),
  transports: [new winston.transports.Console()],
});

const app = express();
app.use(express.json());

// Structured request logging — ECS CloudWatch log groups parse JSON automatically
app.use((req, res, next) => {
  const start = Date.now();
  res.on('finish', () => {
    logger.info('request', {
      method: req.method,
      path: req.path,
      status: res.statusCode,
      duration_ms: Date.now() - start,
      user_agent: req.get('user-agent'),
    });
  });
  next();
});

app.get('/health', (req, res) => {
  res.json({
    status: 'ok',
    version: process.env.APP_VERSION || 'local',
    sha: process.env.BUILD_SHA || 'unknown',
    environment: process.env.NODE_ENV,
    uptime: process.uptime(),
    region: process.env.AWS_REGION || 'local',
  });
});

app.get('/api/status', (req, res) => {
  res.json({
    deployed: true,
    timestamp: new Date().toISOString(),
    version: process.env.APP_VERSION || 'local',
  });
});

const PORT = parseInt(process.env.PORT || '3000');
app.listen(PORT, () => {
  logger.info('server_start', {
    port: PORT,
    environment: process.env.NODE_ENV,
    version: process.env.APP_VERSION,
  });
});

module.exports = app;
