FROM php:8.2-apache

# Enable PHP extensions
RUN docker-php-ext-install mysqli pdo pdo_mysql

# Install Composer inside container
COPY --from=composer:2 /usr/bin/composer /usr/bin/composer

# Copy CodeIgniter project
COPY . /var/www/html/

WORKDIR /var/www/html/

# Enable Apache rewrite for CI routes
RUN a2enmod rewrite

# Install PHP dependencies
RUN composer install